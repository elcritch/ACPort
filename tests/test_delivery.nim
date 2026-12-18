import
  std/[atomics, locks, monotimes, options, os, strutils, times, unittest],
  acport

type Capture = object
  count: Atomic[int]
  ordered: Atomic[bool]

var
  steerLock: Lock
  steerOwner: int
  steerRelease: bool

initLock(steerLock)

proc create(context: RequestContext, request: SessionRequest, data: pointer): SessionResponse {.gcsafe.} =
  ## Supply a deterministic session for bounded delivery tests.
  SessionResponse(sessionId: "delivery")

proc generate(context: RequestContext, request: PromptRequest, data: pointer): PromptResponse {.gcsafe.} =
  ## Produce more history than the client queue can retain at once.
  for index in 0..<512:
    if context.isCancelled(): return PromptResponse(stopReason: cancelled)
    context.sendUpdate(SessionUpdate(sessionId: request.sessionId, kind: agentMessageChunk,
      content: textBlock($index & ":" & repeat('x', 64 * 1024))))
  PromptResponse(stopReason: endTurn)

proc receive(update: SessionUpdate, data: pointer) {.gcsafe.} =
  ## Slow the consumer enough to force notification backpressure.
  let capture = cast[ptr Capture](data)
  let index = parseInt(update.content.text.split(':', 1)[0])
  if index != capture.count.load(): capture.ordered.store(false)
  discard capture.count.fetchAdd(1)
  sleep(1)

proc client(capture: ptr Capture, frameLimit = 128 * 1024): AcpClient =
  ## Run the real stdio transport with a queue smaller than the generated history.
  result = newAcpClient("delivery", "1", ClientHandlers(onUpdate: receive, userData: capture),
    ClientOptions(maxMessageBytes: frameLimit, maxQueuedBytes: 128 * 1024))
  result.connect(getAppFilename(), @["--delivery-agent"])
  discard result.initialize(5000)

proc steerGenerate(context: RequestContext, request: PromptRequest, data: pointer): PromptResponse {.gcsafe.} =
  ## Model lease-handoff steering: a concurrent prompt immediately finishes the prior owner and takes over.
  {.cast(gcsafe).}:
    let text = request.prompt[0].text
    if text == "reject":
      raise rpcError(InvalidParams, "Rejected steer prompt")
    var myId: int
    withLock steerLock:
      inc steerOwner
      myId = steerOwner
      if text == "finish": steerRelease = true
    context.sendUpdate(SessionUpdate(sessionId: request.sessionId, kind: agentMessageChunk,
      content: textBlock("accepted:" & text)))
    while not context.isCancelled():
      withLock steerLock:
        if steerOwner != myId:
          return PromptResponse(stopReason: endTurn)
        if steerRelease:
          steerRelease = false
          return PromptResponse(stopReason: endTurn)
      sleep(5)
    PromptResponse(stopReason: cancelled)

proc steerClient(): AcpClient =
  ## Connect to a fixture agent configured for concurrent steering prompts.
  result = newAcpClient("steer-test", "1")
  result.connect(getAppFilename(), @["--steer-agent"])
  discard result.initialize(5000)

if "--delivery-agent" in commandLineParams():
  let agent = newAcpAgent("delivery-fixture", "1", AgentHandlers(onNewSession: create, onPrompt: generate))
  agent.runStdioAgent()
  agent.close()
elif "--steer-agent" in commandLineParams():
  let agent = newAcpAgent("steer-fixture", "1", AgentHandlers(onNewSession: create, onPrompt: steerGenerate),
    options = AgentOptions(concurrentPrompts: true))
  agent.runStdioAgent()
  agent.close()
else:
  suite "bounded notification delivery":
    test "backpressure preserves every ordered update and prompt completion barrier":
      var capture: Capture
      capture.ordered.store(true)
      let peer = client(addr capture)
      defer: peer.close()
      let session = peer.newSession(getCurrentDir(), timeoutMs = 5000)
      check session.prompt("burst", 30_000).stopReason == endTurn
      check capture.count.load() == 512
      check capture.ordered.load()
    test "oversized frames fail explicitly":
      var capture: Capture
      let peer = client(addr capture, 4096)
      defer: peer.close()
      let session = peer.newSession(getCurrentDir(), timeoutMs = 5000)
      expect AcpProtocolError:
        discard session.prompt("burst", 5000)
    test "closing a saturated connection settles pending work":
      var capture: Capture
      let peer = client(addr capture)
      let session = peer.newSession(getCurrentDir(), timeoutMs = 5000)
      var prompt = session.startPrompt(@[textBlock("burst")])
      while capture.count.load() < 4: sleep(5)
      peer.close()
      check prompt.isReady()
      expect AcpTransportError:
        discard prompt.waitForPrompt(5000)
    test "concurrent steering prompts hand off ownership while preserving active state and idle rejection":
      let peer = steerClient()
      defer: peer.close()
      let session = peer.newSession(getCurrentDir(), timeoutMs = 5000)
      expect AcpRpcError:
        discard session.startSteerPrompt(@[textBlock("idle")])
      var first = session.startPrompt(@[textBlock("hold")])
      sleep(30)
      check session.isPromptActive()
      check first.tryFinishPrompt().isNone
      # Ordinary startPrompt still refuses duplicate active turns.
      expect AcpRpcError:
        discard session.startPrompt(@[textBlock("dup")])
      # Rejected steer leaves the active prompt intact.
      var rejected = session.startSteerPrompt(@[textBlock("reject")])
      expect AcpRpcError:
        discard rejected.waitForPrompt(5000)
      check session.isPromptActive()
      check not first.isReady()
      # Valid steer hands off ownership from first to second, then chained steer finishes cleanly.
      var second = session.startSteerPrompt(@[textBlock("steer-1")])
      check first.waitForPrompt(5000).stopReason == endTurn
      check session.isPromptActive()
      var third = session.startSteerPrompt(@[textBlock("finish")])
      check second.waitForPrompt(5000).stopReason == endTurn
      check third.waitForPrompt(5000).stopReason == endTurn
      check not session.isPromptActive()
    test "dropping a prompt handle leaves the session running until cancelled":
      let peer = steerClient()
      defer: peer.close()
      let session = peer.newSession(getCurrentDir(), timeoutMs = 5000)
      block:
        var prompt = session.startPrompt(@[textBlock("hold")])
        check prompt.tryFinishPrompt().isNone
      check session.isPromptActive()
      session.cancel()
      let deadline = getMonoTime() + initDuration(seconds = 5)
      while session.isPromptActive() and getMonoTime() < deadline:
        sleep(5)
      check not session.isPromptActive()
