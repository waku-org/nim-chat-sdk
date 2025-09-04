# Package

version = "0.0.1"
author = "Waku Chat Team"
description = "Chat features over Waku"
license = "MIT"
srcDir = "src"

### Dependencies
requires "nim >= 2.2.4", "chronicles", "chronos", "db_connector", "flatty", "waku#nimble-fix-next"

task buildSharedLib, "Build shared library for C bindings":
  exec "nim c --mm:refc --app:lib --out:../library/c-bindings/libchatsdk.so chat_sdk/chat_sdk.nim"

task buildStaticLib, "Build static library for C bindings":
  exec "nim c --mm:refc --app:staticLib --out:../library/c-bindings/libchatsdk.a chat_sdk/chat_sdk.nim"

task migrate, "Run database migrations":
  exec "nim c -r apps/run_migration.nim"

task segment, "Run segmentation":
  exec "nim c -r chat_sdk/segmentation.nim"

task subscribe, "Run waku subscription service":
  exec "nim c -r apps/waku_subscriber.nim"

task publish, "Run waku publishing service":
  exec "nim c -r apps/waku_publisher.nim"
