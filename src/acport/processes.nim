import
  std/[monotimes, os, posix, strtabs, times],
  chronos/[asyncloop, asyncproc, osutils]

type
  ChildProcess* = object
    pid*: Pid
    inputFd*, outputFd*, errorFd*: cint
    process: AsyncProcessRef

const
  ShutdownGraceMs = 3000

proc spawnChdir(actions: var Tposix_spawn_file_actions, directory: cstring): cint
  {.importc: "posix_spawn_file_actions_addchdir_np", header: "<spawn.h>".}

proc check(code: cint) =
  ## Convert POSIX spawn return codes into operating-system exceptions.
  if code != 0: raiseOSError(OSErrorCode(code))

proc spawnInDirectory(command: string, args: seq[string], workingDir: string,
    environment: StringTableRef, input, output, error: cint): Pid =
  ## Apply the working directory in the child. Chronos 4.6 changes the parent's cwd.
  var
    actions: Tposix_spawn_file_actions
    attributes: Tposix_spawnattr
  check posix_spawn_file_actions_init(actions)
  defer: discard posix_spawn_file_actions_destroy(actions)
  check posix_spawnattr_init(attributes)
  defer: discard posix_spawnattr_destroy(attributes)
  check posix_spawn_file_actions_adddup2(actions, input, 0)
  check posix_spawn_file_actions_adddup2(actions, output, 1)
  check posix_spawn_file_actions_adddup2(actions, error, 2)
  check spawnChdir(actions, workingDir.cstring)
  var mask: Sigset
  discard sigemptyset(mask)
  check posix_spawnattr_setsigmask(attributes, mask)
  check posix_spawnattr_setpgroup(attributes, 0)
  check posix_spawnattr_setflags(attributes, POSIX_SPAWN_SETPGROUP or POSIX_SPAWN_SETSIGMASK)
  var values: seq[string]
  for key, value in environment: values.add(key & "=" & value)
  let
    argv = allocCStringArray(@[command] & args)
    envp = allocCStringArray(values)
  defer:
    deallocCStringArray(argv)
    deallocCStringArray(envp)
  check posix_spawnp(result, command.cstring, actions, attributes, argv, envp)

proc spawnAgent*(command: string, args: seq[string], workingDir: string,
    overrides: StringTableRef): ChildProcess =
  ## Spawn with separate pipes and a dedicated process group for the threaded transport.
  var
    pipes: array[3, array[2, cint]]
    opened = 0
  defer:
    for i in 0 ..< opened:
      for fd in pipes[i]:
        if fd >= 0: discard posix.close(fd)
  const pipeFlags = {DescriptorFlag.CloseOnExec}
  for pipe in pipes.mitems:
    let created = createOsPipe(pipeFlags, pipeFlags)
    if created.isErr(): raiseOSError(created.error())
    let ends = created.get()
    pipe = [ends.read, ends.write]
    inc opened
    for fd in pipe.mitems:
      if fd < 3:
        let moved = fcntl(fd, F_DUPFD_CLOEXEC, 3)
        if moved < 0: raiseOSError(osLastError())
        discard posix.close(fd)
        fd = moved

  var environment = newStringTable(modeCaseSensitive)
  for key, value in envPairs(): environment[key] = value
  if overrides != nil:
    for key, value in overrides: environment[key] = value
  let (input, output, error) = (pipes[0][0], pipes[1][1], pipes[2][1])
  if workingDir.len > 0:
    result.pid = spawnInDirectory(command, args, workingDir, environment, input, output, error)
  else:
    try:
      result.process = waitFor asyncproc.startProcess(command, arguments = args,
        environment = environment, options = {AsyncProcessOption.UsePath, AsyncProcessOption.ProcessGroup},
        stdinHandle = ProcessStreamHandle.init(AsyncFD(input)),
        stdoutHandle = ProcessStreamHandle.init(AsyncFD(output)),
        stderrHandle = ProcessStreamHandle.init(AsyncFD(error)))
    except AsyncProcessError as cause:
      raise newException(OSError, cause.msg, cause)
    result.pid = Pid(result.process.pid())
  result.inputFd = pipes[0][1]
  result.outputFd = pipes[1][0]
  result.errorFd = pipes[2][0]
  pipes[0][1] = -1
  pipes[1][0] = -1
  pipes[2][0] = -1

proc waitUntil(child: ChildProcess, timeoutMs: int): bool =
  ## Reap the owned child within a monotonic deadline.
  # Poll Chronos's exit status because SIGCHLD may go to another application thread.
  let started = getMonoTime()
  while true:
    if child.process != nil:
      let code = child.process.peekExitCode()
      if code.isErr():
        if code.error() == OSErrorCode(posix.ECHILD): return true
        raiseOSError(code.error())
      if code.get() != -1: return true
    else:
      var status: cint
      let resultPid = waitpid(child.pid, status, WNOHANG)
      if resultPid == child.pid or (resultPid < 0 and errno == posix.ECHILD): return true
      if resultPid < 0 and errno != EINTR: raiseOSError(osLastError())
    if (getMonoTime() - started).inMilliseconds >= timeoutMs: return false
    sleep(10)

proc close*(child: var ChildProcess) =
  ## Close stdin, allow graceful exit, then terminate the owned process group if needed.
  if child.pid == 0: return
  defer:
    discard posix.close(child.outputFd)
    discard posix.close(child.errorFd)
    child.pid = 0
    if child.process != nil:
      waitFor child.process.closeWait()
      child.process = nil
  discard posix.close(child.inputFd)
  child.inputFd = -1
  if not child.waitUntil(ShutdownGraceMs):
    discard posix.kill(-child.pid, SIGTERM)
    if not child.waitUntil(ShutdownGraceMs):
      discard posix.kill(-child.pid, SIGKILL)
      var status: cint
      while waitpid(child.pid, status, 0) < 0:
        if errno != EINTR: break
