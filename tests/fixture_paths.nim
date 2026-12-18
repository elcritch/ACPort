import std/os

proc fixturePath*(name: string): string =
  ## Resolve a test executable built by Make for the current platform.
  absolutePath("build" / name.addFileExt(ExeExt))
