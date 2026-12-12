#import <AppKit/AppKit.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <node_api.h>

static bool hasEntitlement(CFStringRef name) {
  SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
  if (!task) return false;
  CFTypeRef value = SecTaskCopyValueForEntitlement(task, name, NULL);
  CFRelease(task);
  if (!value) return false;
  CFRelease(value);
  return true;
}

static napi_value Entitled(napi_env env, napi_callback_info info) {
  napi_value out;
  napi_get_boolean(env, hasEntitlement(CFSTR("com.apple.developer.associated-domains")) &&
                            hasEntitlement(CFSTR("keychain-access-groups")), &out);
  return out;
}

static NSString *stringArg(napi_env env, napi_value v) {
  size_t len = 0;
  if (napi_get_value_string_utf8(env, v, NULL, 0, &len) != napi_ok || len > 4096) return nil;
  char *buf = (char *)malloc(len + 1);
  napi_get_value_string_utf8(env, v, buf, len + 1, &len);
  NSString *s = [[NSString alloc] initWithBytes:buf length:len encoding:NSUTF8StringEncoding];
  free(buf);
  return s;
}

static NSData *bufferArg(napi_env env, napi_value v) {
  bool is = false;
  napi_is_buffer(env, v, &is);
  if (!is) return nil;
  void *data;
  size_t len;
  napi_get_buffer_info(env, v, &data, &len);
  return [NSData dataWithBytes:data length:len];
}

static napi_value bufferOf(napi_env env, NSData *d) {
  napi_value out;
  void *copy;
  napi_create_buffer_copy(env, d.length, d.bytes, &copy, &out);
  return out;
}

static napi_value KeychainRead(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  napi_value result;
  napi_get_null(env, &result);
  if (argc < 2) return result;
  NSString *service = stringArg(env, argv[0]);
  NSString *account = stringArg(env, argv[1]);
  if (!service || !account) return result;
  NSDictionary *q = @{
    (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
    (__bridge id)kSecAttrService : service,
    (__bridge id)kSecAttrAccount : account,
    (__bridge id)kSecAttrSynchronizable : @YES,
    (__bridge id)kSecUseDataProtectionKeychain : @YES,
    (__bridge id)kSecReturnData : @YES,
    (__bridge id)kSecMatchLimit : (__bridge id)kSecMatchLimitOne
  };
  CFTypeRef found = NULL;
  if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &found) == errSecSuccess && found) {
    NSData *data = (__bridge_transfer NSData *)found;
    if ([data isKindOfClass:[NSData class]]) result = bufferOf(env, data);
  }
  return result;
}

struct Outcome {
  napi_deferred deferred;
  NSData *credential;
  NSData *prf;
  const char *code;
};

static void settle(napi_env env, napi_value, void *, void *data) {
  Outcome *o = (Outcome *)data;
  if (env) {
    if (o->code) {
      napi_value msg, code, err;
      napi_create_string_utf8(env, o->code, NAPI_AUTO_LENGTH, &msg);
      napi_create_string_utf8(env, o->code, NAPI_AUTO_LENGTH, &code);
      napi_create_error(env, code, msg, &err);
      napi_set_named_property(env, err, "code", code);
      napi_reject_deferred(env, o->deferred, err);
    } else {
      napi_value out;
      napi_create_object(env, &out);
      napi_set_named_property(env, out, "credential", bufferOf(env, o->credential));
      napi_set_named_property(env, out, "prf", bufferOf(env, o->prf));
      napi_resolve_deferred(env, o->deferred, out);
    }
  }
  delete o;
}

API_AVAILABLE(macos(15.0))
@interface MPKAsk : NSObject <ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding>
@property(nonatomic) ASAuthorizationController *controller;
@property(nonatomic) MPKAsk *keep;
@property(nonatomic) napi_threadsafe_function tsfn;
@property(nonatomic) Outcome *outcome;
@end

@implementation MPKAsk
- (void)finish:(const char *)code credential:(NSData *)credential prf:(NSData *)prf {
  if (!self.outcome) return;
  Outcome *o = self.outcome;
  self.outcome = NULL;
  o->code = code;
  o->credential = credential;
  o->prf = prf;
  napi_call_threadsafe_function(self.tsfn, o, napi_tsfn_blocking);
  napi_release_threadsafe_function(self.tsfn, napi_tsfn_release);
  self.controller = nil;
  self.keep = nil;
}

- (void)authorizationController:(ASAuthorizationController *)controller
    didCompleteWithAuthorization:(ASAuthorization *)authorization {
  id credential = authorization.credential;
  if (![credential isKindOfClass:[ASAuthorizationPlatformPublicKeyCredentialAssertion class]]) {
    [self finish:"failed" credential:nil prf:nil];
    return;
  }
  ASAuthorizationPlatformPublicKeyCredentialAssertion *assertion = credential;
  NSData *prf = assertion.prf.first;
  if (!assertion.credentialID) [self finish:"failed" credential:nil prf:nil];
  else if (prf.length != 32) [self finish:"no_prf" credential:nil prf:nil];
  else [self finish:NULL credential:assertion.credentialID prf:prf];
}

- (void)authorizationController:(ASAuthorizationController *)controller didCompleteWithError:(NSError *)error {
  bool cancelled = [error.domain isEqualToString:ASAuthorizationErrorDomain] && error.code == ASAuthorizationErrorCanceled;
  [self finish:cancelled ? "cancelled" : "failed" credential:nil prf:nil];
}

- (ASPresentationAnchor)presentationAnchorForAuthorizationController:(ASAuthorizationController *)controller {
  NSWindow *w = NSApp.keyWindow ?: NSApp.mainWindow ?: NSApp.windows.firstObject;
  return w ?: [[NSWindow alloc] init];
}
@end

static napi_value Assert(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value argv[3];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  napi_deferred deferred;
  napi_value promise;
  napi_create_promise(env, &deferred, &promise);

  Outcome *o = new Outcome{deferred, nil, nil, NULL};
  NSString *rp = argc > 0 ? stringArg(env, argv[0]) : nil;
  NSData *salt = argc > 1 ? bufferArg(env, argv[1]) : nil;
  NSMutableArray *allow = [NSMutableArray array];
  if (argc > 2) {
    uint32_t n = 0;
    napi_get_array_length(env, argv[2], &n);
    for (uint32_t i = 0; i < n && i < 64; i++) {
      napi_value item;
      napi_get_element(env, argv[2], i, &item);
      NSData *id_ = bufferArg(env, item);
      if (id_.length) [allow addObject:id_];
    }
  }

  if (@available(macOS 15.0, *)) {
    if (rp && salt.length) {
      napi_value name;
      napi_create_string_utf8(env, "macpasskey", NAPI_AUTO_LENGTH, &name);
      napi_threadsafe_function tsfn;
      napi_create_threadsafe_function(env, NULL, NULL, name, 0, 1, NULL, NULL, NULL, settle, &tsfn);

      uint8_t challenge[32];
      arc4random_buf(challenge, sizeof challenge);
      ASAuthorizationPlatformPublicKeyCredentialProvider *provider =
          [[ASAuthorizationPlatformPublicKeyCredentialProvider alloc] initWithRelyingPartyIdentifier:rp];
      ASAuthorizationPlatformPublicKeyCredentialAssertionRequest *request =
          [provider createCredentialAssertionRequestWithChallenge:[NSData dataWithBytes:challenge length:32]];
      request.userVerificationPreference = ASAuthorizationPublicKeyCredentialUserVerificationPreferenceRequired;
      NSMutableArray *descriptors = [NSMutableArray array];
      for (NSData *id_ in allow)
        [descriptors addObject:[[ASAuthorizationPlatformPublicKeyCredentialDescriptor alloc] initWithCredentialID:id_]];
      request.allowedCredentials = descriptors;
      ASAuthorizationPublicKeyCredentialPRFAssertionInputValues *values =
          [[ASAuthorizationPublicKeyCredentialPRFAssertionInputValues alloc] initWithSaltInput1:salt saltInput2:nil];
      request.prf = [[ASAuthorizationPublicKeyCredentialPRFAssertionInput alloc] initWithInputValues:values
                                                                             perCredentialInputValues:nil];

      MPKAsk *ask = [[MPKAsk alloc] init];
      ask.tsfn = tsfn;
      ask.outcome = o;
      ask.keep = ask;
      ask.controller = [[ASAuthorizationController alloc] initWithAuthorizationRequests:@[ request ]];
      ask.controller.delegate = ask;
      ask.controller.presentationContextProvider = ask;
      [ask.controller performRequests];
      return promise;
    }
  }
  o->code = "unavailable";
  settle(env, NULL, NULL, o);
  return promise;
}

static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor props[] = {
      {"entitled", NULL, Entitled, NULL, NULL, NULL, napi_default, NULL},
      {"keychainRead", NULL, KeychainRead, NULL, NULL, NULL, napi_default, NULL},
      {"assert", NULL, Assert, NULL, NULL, NULL, napi_default, NULL},
  };
  napi_define_properties(env, exports, sizeof props / sizeof *props, props);
  return exports;
}

NAPI_MODULE(NODE_GYP_MODULE_NAME, Init)
