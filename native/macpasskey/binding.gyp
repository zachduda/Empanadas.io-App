{
  "targets": [{
    "target_name": "macpasskey",
    "sources": ["macpasskey.mm"],
    "defines": ["NAPI_VERSION=8"],
    "xcode_settings": {
      "CLANG_ENABLE_OBJC_ARC": "YES",
      "MACOSX_DEPLOYMENT_TARGET": "11.0",
      "OTHER_CFLAGS": ["-arch arm64", "-arch x86_64"],
      "OTHER_CPLUSPLUSFLAGS": ["-arch arm64", "-arch x86_64"],
      "OTHER_LDFLAGS": ["-arch arm64", "-arch x86_64"]
    },
    "link_settings": {
      "libraries": ["-framework AuthenticationServices", "-framework Security", "-framework AppKit", "-framework Foundation"]
    }
  }]
}
