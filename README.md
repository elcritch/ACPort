# ACPort

![Racha beside a glowing crystal in an orbital relay chamber](static/relay_chamber.png "An orbital relay chamber")

**Bring coding agents into your Nim tools.**

ACPort implements the [Agent Client Protocol](https://agentclientprotocol.com/)
for Nim. Build an agent-powered editor, terminal application or workflow with
streamed responses, tool activity and permission prompts through a common
interface. It has been tested with Codex, Claude and Grok.

It works both ways: connect your application to existing agents, or build your
own Nim agent for ACP-compatible clients. A sibling of
[MCPort](https://github.com/monofuel/MCPort).

The library supports **ACP v1 over stdio on Linux, macOS, and Windows**, using
synchronous APIs and threads. Its only package dependency is
[jsony](https://github.com/treeform/jsony).

Use `client.startExtension(methodName, params)` for a custom request while
a prompt is running. Poll the returned handle with `tryFinishExtension()`
or collect it with `waitForExtension(timeoutMs)`. A reply or error consumes
the handle. Dropping it releases the waiter and leaves the peer running.

## Try it

Requires Linux, macOS 10.15 or later, or Windows, plus Nim 2.0+,
Nimby 0.2.3+, GNU Make and a POSIX shell such as the MSYS2 shell on Windows.
To connect to an existing agent, install and authenticate its ACP executable
separately. On Windows, pass an executable and its arguments, such as `node.exe`
followed by a JavaScript adapter's entry point.

```sh
mkdir acport-workspace
cd acport-workspace
nimby create
git clone https://github.com/monofuel/ACPort.git
cd ACPort
make setup
make examples
```

For example, with `codex-acp` available on your PATH:

```sh
./build/example-client codex-acp "Summarize this project."
```

See the runnable [client](examples/client.nim) and [agent](examples/agent.nim)
examples for a starting point. API documentation lives in the source's Nimdoc
comments, starting with [acport](src/acport.nim).

## Development

```sh
make check
make test-arc
make test-orc
```

[Protocol coverage](COVERAGE.md) describes the supported ACP surface.
[Release notes](CHANGELOG.md) track changes between versions.

## License

MIT.
