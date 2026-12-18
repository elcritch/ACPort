import
  std/[algorithm, os, strtabs, strutils, winlean],
  ./stdio_handles

type
  ChildProcess* = object
    process, job: Handle
    inputFd*, outputFd*, errorFd*: StdioHandle

  StartupInfoEx = object
    startupInfo: STARTUPINFO
    attributeList: pointer

  JobBasicLimits {.importc: "JOBOBJECT_BASIC_LIMIT_INFORMATION", header: "<windows.h>", bycopy.} = object
    limitFlags {.importc: "LimitFlags".}: DWORD

  JobLimits {.importc: "JOBOBJECT_EXTENDED_LIMIT_INFORMATION", header: "<windows.h>", bycopy.} = object
    basic {.importc: "BasicLimitInformation".}: JobBasicLimits

const
  CreateSuspended = 0x00000004'i32
  CreateUnicodeEnvironment = 0x00000400'i32
  ExtendedStartupInfoPresent = 0x00080000'i32
  ProcThreadAttributeHandleList = 0x00020002'u
  JobObjectExtendedLimitInformation = 9'i32
  JobObjectLimitKillOnJobClose = 0x00002000'i32
  ShutdownGraceMs = 3000'i32

{.push stdcall, dynlib: "kernel32".}
proc initializeProcThreadAttributeList(list: pointer, count, flags: DWORD,
    size: var csize_t): WINBOOL {.importc: "InitializeProcThreadAttributeList".}
proc updateProcThreadAttribute(list: pointer, flags: DWORD, attribute: uint,
    value: pointer, size: csize_t, previous, returned: pointer): WINBOOL
    {.importc: "UpdateProcThreadAttribute".}
proc deleteProcThreadAttributeList(list: pointer) {.importc: "DeleteProcThreadAttributeList".}
proc createJobObject(attributes: pointer, name: WideCString): Handle {.importc: "CreateJobObjectW".}
proc setInformationJobObject(job: Handle, infoClass: int32, info: pointer, length: DWORD): WINBOOL
    {.importc: "SetInformationJobObject".}
proc assignProcessToJobObject(job, process: Handle): WINBOOL {.importc: "AssignProcessToJobObject".}
proc terminateJobObject(job: Handle, code: DWORD): WINBOOL {.importc: "TerminateJobObject".}
{.pop.}

proc closeHandleIfOpen(handle: Handle) =
  ## Release an initialized Windows handle.
  if hasStdioHandle(handle): discard closeHandle(handle)

proc makePipe(inheritedEnd: range[0..1]): array[2, Handle] =
  ## Open binary pipe handles and mark the child end for explicit inheritance.
  var attributes = SECURITY_ATTRIBUTES(nLength: int32(sizeof(SECURITY_ATTRIBUTES)))
  if createPipe(result[0], result[1], attributes, 0) == 0: raiseOSError(osLastError())
  if setHandleInformation(result[inheritedEnd], HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT) == 0:
    let error = osLastError()
    closeHandleIfOpen(result[0])
    closeHandleIfOpen(result[1])
    raiseOSError(error)

proc environmentBlock(overrides: StringTableRef): WideCStringObj =
  ## Merge case-insensitive overrides into the inherited UTF-16 environment.
  if overrides == nil or overrides.len == 0: return
  let environment = newStringTable(modeCaseInsensitive)
  for key, value in envPairs():
    if key.len > 0:
      environment[key] = value
    else:
      # envPairs splits the leading '=' of Windows drive entries such as '=C:'.
      let separator = value.find('=')
      if separator > 0:
        environment["=" & value[0 ..< separator]] = value[separator + 1 .. ^1]
  for key, value in overrides: environment[key] = value
  var names: seq[string]
  for key in environment.keys(): names.add(key)
  names.sort(cmpIgnoreCase)
  var data = ""
  for key in names: data.add(key & "=" & environment[key] & "\0")
  newWideCString(data)

proc spawnAgent*(command: string, args: seq[string], workingDir: string,
    overrides: StringTableRef): ChildProcess =
  ## Launch a native executable with separate pipes and a job for its descendants.
  var pipes: array[3, array[2, Handle]]
  defer:
    for pipe in pipes:
      for handle in pipe: closeHandleIfOpen(handle)
  pipes[0] = makePipe(0)
  pipes[1] = makePipe(1)
  pipes[2] = makePipe(1)
  var inherited = [pipes[0][0], pipes[1][1], pipes[2][1]]

  var attributeBytes: csize_t
  discard initializeProcThreadAttributeList(nil, 1, 0, attributeBytes)
  if attributeBytes == 0: raiseOSError(osLastError())
  let attributes = alloc(attributeBytes)
  defer: dealloc(attributes)
  if initializeProcThreadAttributeList(attributes, 1, 0, attributeBytes) == 0:
    raiseOSError(osLastError())
  defer: deleteProcThreadAttributeList(attributes)
  if updateProcThreadAttribute(attributes, 0, ProcThreadAttributeHandleList,
      addr inherited, csize_t(sizeof(inherited)), nil, nil) == 0:
    raiseOSError(osLastError())

  let job = createJobObject(nil, nil)
  if job == 0: raiseOSError(osLastError())
  defer:
    if result.job == 0: discard closeHandle(job)
  var limits: JobLimits
  limits.basic.limitFlags = JobObjectLimitKillOnJobClose
  if setInformationJobObject(job, JobObjectExtendedLimitInformation, addr limits,
      DWORD(sizeof(limits))) == 0:
    raiseOSError(osLastError())

  let
    executable = if workingDir.len > 0 and not command.isAbsolute and {'/', '\\'} in command:
      absolutePath(command, absolutePath(workingDir))
    else: command
    commandLine = newWideCString(quoteShellCommand(@[executable] & args))
    environment = environmentBlock(overrides)
    directory = if workingDir.len > 0: newWideCString(workingDir) else: default(WideCStringObj)
  var
    startup = StartupInfoEx(startupInfo: STARTUPINFO(cb: int32(sizeof(StartupInfoEx)),
      dwFlags: STARTF_USESTDHANDLES, hStdInput: inherited[0], hStdOutput: inherited[1],
      hStdError: inherited[2]), attributeList: attributes)
    info: PROCESS_INFORMATION
  const flags = CreateSuspended or CreateUnicodeEnvironment or ExtendedStartupInfoPresent
  if createProcessW(nil, commandLine, nil, nil, 1, flags, environment, directory,
      startup.startupInfo, info) == 0:
    raiseOSError(osLastError())
  defer:
    discard closeHandle(info.hThread)
    if result.process == 0:
      discard terminateProcess(info.hProcess, 1)
      discard waitForSingleObject(info.hProcess, -1)
      discard closeHandle(info.hProcess)
  if assignProcessToJobObject(job, info.hProcess) == 0: raiseOSError(osLastError())
  if resumeThread(info.hThread) == -1: raiseOSError(osLastError())

  result = ChildProcess(process: info.hProcess, job: job, inputFd: pipes[0][1],
    outputFd: pipes[1][0], errorFd: pipes[2][0])
  pipes[0][1] = 0
  pipes[1][0] = 0
  pipes[2][0] = 0

proc terminate*(child: ChildProcess) =
  ## Terminate the owned Windows job, including any descendants.
  if terminateJobObject(child.job, 1) == 0: raiseOSError(osLastError())

proc tryExitCode*(child: ChildProcess, code: var uint32): bool =
  ## Read the process exit code once its handle is signaled.
  case waitForSingleObject(child.process, 0)
  of WAIT_TIMEOUT: return false
  of WAIT_OBJECT_0:
    var status: int32
    if getExitCodeProcess(child.process, status) == 0: raiseOSError(osLastError())
    code = cast[uint32](status)
    return true
  else: raiseOSError(osLastError())

proc close*(child: var ChildProcess) =
  ## Close stdin, give the child a grace period, then release the whole job.
  if child.process == 0: return
  defer:
    closeHandleIfOpen(child.job)
    closeHandleIfOpen(child.process)
    closeHandleIfOpen(child.outputFd)
    closeHandleIfOpen(child.errorFd)
    child = default(ChildProcess)
  closeHandleIfOpen(child.inputFd)
  case waitForSingleObject(child.process, ShutdownGraceMs)
  of WAIT_OBJECT_0: discard
  of WAIT_TIMEOUT:
    child.terminate()
    if waitForSingleObject(child.process, -1) != WAIT_OBJECT_0: raiseOSError(osLastError())
  else: raiseOSError(osLastError())
