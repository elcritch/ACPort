when defined(windows):
  import std/winlean

  type StdioHandle* = Handle
  const NoStdioHandle* = StdioHandle(0)
else:
  type StdioHandle* = cint
  const NoStdioHandle* = StdioHandle(-1)

proc hasStdioHandle*(handle: StdioHandle): bool =
  ## Check whether a pipe or inherited standard handle is available.
  when defined(windows): handle != 0 and handle != -1
  else: handle >= 0

proc standardInput*(): StdioHandle =
  ## Borrow the calling process's standard input handle.
  when defined(windows): getStdHandle(STD_INPUT_HANDLE)
  else: 0

proc standardOutput*(): StdioHandle =
  ## Borrow the calling process's standard output handle.
  when defined(windows): getStdHandle(STD_OUTPUT_HANDLE)
  else: 1
