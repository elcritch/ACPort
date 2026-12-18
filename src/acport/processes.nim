when defined(windows):
  import ./processes_windows
  export processes_windows
else:
  import ./processes_posix
  export processes_posix
