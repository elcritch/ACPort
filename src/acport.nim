## Threaded Agent Client Protocol clients and agents over stdio.

when not (defined(linux) or defined(macosx) or defined(windows)):
  {.error: "ACPort stdio transport supports Linux, macOS, and Windows.".}

import
  acport/[api, auth_protocol, elicitation_protocol, events_protocol, host_protocol, protocol, session_protocol]

export api, auth_protocol, elicitation_protocol, events_protocol, host_protocol, protocol, session_protocol
