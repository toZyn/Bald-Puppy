# Bald Puppy

A LuaJIT coding agent for Linux terminals. Start a conversation, review Markdown, work with local files and use tools from MCP servers. The terminal starts without a model connection. Sending a prompt requires a configured model.

Bald Puppy is based on [Pi 1.12.0](https://github.com/earendil-works/pi/tree/58ac65df2476a35430267a9d0c77fb9f9cb9a5a4). It runs Lua extensions. JavaScript and TypeScript extensions require porting.

## Install

Install with one command. The script detects the operating system, architecture, libc, package manager and privileges, installs the missing runtime pieces (LuaJIT, lua-cjson, libcurl, libunistring, Bash and the command line tools), downloads the sources and runs `make install`.

```sh
curl -fsSL https://raw.githubusercontent.com/toZyn/Bald-Puppy/main/install.sh | sh
```

Pass options after `sh -s --`:

```sh
curl -fsSL https://raw.githubusercontent.com/toZyn/Bald-Puppy/main/install.sh | sh -s -- --yes
```

| Option | Environment | Effect |
| --- | --- | --- |
| `--version REF` | `BALD_PUPPY_VERSION` | Branch, tag or commit to install (default `main`) |
| `--prefix DIR` | `BALD_PUPPY_PREFIX` | Installation prefix. Default: `~/.local`, `/usr/local` as root, `$PREFIX` on Termux |
| `--yes`, `-y` | | Non-interactive. Without it, the script asks for confirmation only when a terminal is available |
| `--uninstall` | | Remove Bald Puppy and the PATH lines the installer added |
| `--dry-run` | | Print the steps without changing anything |
| `--help` | | Show the options |
| | `BALD_PUPPY_REPO` | GitHub repository to download from (default `toZyn/Bald-Puppy`) |
| | `NO_COLOR` | Disable colored output |

The installer supports Linux, WSL, macOS and Termux. It works with apt, dnf, yum, pacman, apk, zypper, brew and Termux's pkg. When the distribution has no lua-cjson package, it builds lua-cjson with LuaRocks into the prefix. It puts `bald-puppy` in `PREFIX/bin` and adds that directory to PATH in `~/.profile`, `~/.bashrc`, `~/.zshrc` and fish's `conf.d` when needed. Running it again updates the installation. System packages need root or sudo, and the script prints every sudo command before running it. Bald Puppy does not run natively on Windows; use WSL.

No API key is needed during installation. Start `bald-puppy` and use `/login` or `/connect` to configure a provider.

To uninstall:

```sh
curl -fsSL https://raw.githubusercontent.com/toZyn/Bald-Puppy/main/install.sh | sh -s -- --uninstall --yes
```

Uninstalling keeps your settings and saved keys in `~/.pi-lua` and `~/.pi-lua-auth`.

### Manual install

Clone the current snapshot to avoid downloading older history.

```sh
git clone --depth=1 https://github.com/toZyn/Bald-Puppy.git
cd Bald-Puppy
```

Choose the package command for your system.

```sh
# Debian 13
sudo apt install luajit lua-cjson libcurl4t64 libunistring5 bash coreutils ripgrep util-linux findutils make ca-certificates

# Alpine
apk add luajit lua5.1-cjson libcurl libunistring bash coreutils ripgrep util-linux findutils make ca-certificates
```

Install for the current user.

```sh
make install
export PATH="$HOME/.local/bin:$PATH"
bald-puppy
```

For an existing Termux installation, update from the checkout with the same prefix.

```sh
git pull --ff-only origin main
make install PREFIX="$PREFIX"
bald-puppy
```

The launcher also accepts the name `pi-lua`. Run `make check` to check LuaJIT, cjson, libcurl and Bash. If `cjson.safe` is missing, install LuaRocks, a C compiler and Lua 5.1 development headers. Run `make deps PREFIX="$HOME/.local"` before installing, using the same prefix for both steps. Set `PREFIX`, `BINDIR`, `LIBDIR`, `LUAJIT` or `SHELL_PATH` to override defaults. Use `make uninstall` with the same prefix to remove the installation.

Run from source with `luajit src/pi.lua`. On Debian 13 amd64, `make deb` uses dpkg-deb to build `pi-lua_amd64.deb`. Set `DEB_OUTPUT` to change its destination. Linux FFI calls and terminal behavior can vary on Android and across architectures.

## First session

1. Run `bald-puppy` in your project directory.
2. Type `/login` or `/connect` to choose a provider. Enter the key in the masked field. For a local model, try `/model ollama/qwen` with an installed model name.
3. Open `/model` to filter the catalog. Use the arrow keys and Enter to select a model. Press Esc to go back.
4. Type your request. Use `/help` for the searchable command palette.

**Tool access** — Enabled tools can run commands and modify files with your account permissions without prompting. Use `--no-tools` for chat or `--tools read,find,grep,ls` for a read-only tool selection. Trusted extensions run in the same process with your permissions. Tool selection does not sandbox extensions.

```sh
bald-puppy --list-models
bald-puppy --no-tools --no-session -p "Explain Lua coroutines"
bald-puppy --tools read,find,grep,ls -p "Summarize this project"
bald-puppy --provider llama.cpp --base-url http://127.0.0.1:8080 --model local
bald-puppy --help
```

## Terminal controls

| Action | Control |
| --- | --- |
| Browse commands or complete a name | Ctrl+P or /, then Tab |
| Select or cycle models | Ctrl+L or Ctrl+N |
| Change reasoning level | Shift+Tab |
| Show tool details or provider thinking blocks | Ctrl+O or Ctrl+T |
| Send a message or queue a follow-up | Enter or Alt+Enter |
| Insert a line break | Ctrl+J |
| Review history | Page Up, Page Down or mouse wheel |
| Cancel a turn or dismiss a panel | Esc |
| Quit with an empty editor | Ctrl+D |

Assistant replies support headings, bold, emphasis, strikethrough, inline and fenced code, quotes, lists, task markers, links and simple pipe tables. Tables use labeled rows to fit narrow terminals. Tagged thinking is filtered from the transcript view. Unmarked text cannot be reliably distinguished from a final answer. Display filtering does not redact session files.

The puppy stays in the conversation header and reacts to the agent writing, running tools, searching, waiting for an answer and resting. Typing in the editor leaves the puppy alone. Short terminals use a four-row header. Each batch of tool calls gets one aggregated summary directly below the text that preceded it. If the assistant writes more text and runs more tools, a new summary appears below that text, and earlier summaries remain. Each completed reply ends with a divider. Individual tool arguments stay collapsed during streaming. The header shows the selected model, enabled tool count, session call count and agent status. Successful edits include a red and green preview. Ctrl+O expands details. The streaming parser stops repeated long prose paragraphs and displays a warning.

Use `/motion` to toggle animation or start with `NO_MOTION=1 bald-puppy`. Set `NO_COLOR=1` for monochrome output.

Esc marks interrupted answers as `Cancelled`. The session keeps partial text for review. Subsequent model requests omit a cancelled prompt and its partial reply if no tool round intervened. Completed tool activity stays in context.

### Inspecting tool calls

Use `/calls` for the latest request, `/calls 2` for its second call, `/calls write` to filter by tool, or `/calls all` for the active session branch. The panel displays stored arguments, results, IDs, timing, status and available metadata. Page Up and Page Down scroll. Esc closes the panel. Tool output can contain sensitive data. Images are labeled by type and any output already truncated by a tool stays truncated.

### Commands

| Task | Commands |
| --- | --- |
| Account and models | `/login`, `/logout`, `/model`, `/llama`, `/thinking`, `/scoped-models` |
| Workspace | `/trust`, `/reload`, `/settings`, `/skills`, `/mcp`, `/calls`, `/search`, `/ask` |
| Conversation | `/new`, `/name`, `/session`, `/resume`, `/tree`, `/fork`, `/clone`, `/compact` |
| Transfer | `/copy`, `/export`, `/import`, `/share` |
| Interface | `/help`, `/hotkeys`, `/motion`, `/changelog`, `/bug`, `/quit` |

Use `/scoped-models openai/*,anthropic/*` to restrict model cycling and `/scoped-models all` to reset it. `/copy` requires a system clipboard utility. `/share gist` uploads conversation HTML and tool output through the GitHub CLI. Anyone with the link can read it.

## Agent tools

The default set includes `read`, `bash`, `edit`, `write` and `web_search`. The terminal adds `ask_user`. Skill discovery adds `load_skill` when skills exist. A custom `defaultTools` list in `settings.json` or an explicit `--tools` selection overrides these defaults.

- **Web search** uses DuckDuckGo Lite with a Bing RSS fallback over HTTPS without a search API key. Run `/search LuaJIT` directly in the terminal even before connecting a model. The query goes to DuckDuckGo and, if it returns no usable links, to Bing. Repeated queries and consecutive failures are limited within a request. Keep secrets out of queries. The agent receives up to ten titles, links and snippets. These are untrusted search results. Availability, relevance and rate limits depend on the public service. Search does not retrieve the full linked pages.
- **Questions** let the model request a decision in the interactive terminal. Ordinary numbered lists remain text. Use `/ask about the deployment` to request a model-generated question. For a specific choice, type `/ask Which target? | Local | Staging` to open the picker directly. Select an option with the arrows and Enter or type a custom response. Esc cancels the turn. Answers return to the model as tool results and can be saved in the session. Never type credentials into a model question.
- **Additional tools** include `find`, `grep`, `ls`, `tool_search` and `codemode`. Use a model that supports tool calls. The model decides when to call an available tool.

## Configuration

User files live under `~/.pi-lua/agent`. Set `PI_CODING_AGENT_DIR` to change the root. Project files under `.pi` require `--trust-project` or `/trust yes`. Use `/trust no` to revoke that decision and `/reload` to pick up changes. Review project settings, scripts and extensions before granting trust.

### Providers

`PI_PROVIDER` and `PI_MODEL` set defaults. The built-in catalog includes Ollama, llama.cpp, Chat Completions, Responses, Anthropic Messages and Google Gemini. Catalog entries describe models and estimated prices. Actual access depends on your account.

| Adapter | Usual credentials |
| --- | --- |
| Ollama | Local server on port 11434 |
| llama.cpp | LLAMA_API_KEY if required |
| OpenAI and Responses | OPENAI_API_KEY |
| Anthropic | ANTHROPIC_API_KEY |
| Google Gemini | GEMINI_API_KEY |
| Azure OpenAI | AZURE_OPENAI_API_KEY with AZURE_OPENAI_RESOURCE_NAME or AZURE_OPENAI_BASE_URL |
| Cloudflare Workers AI | CLOUDFLARE_API_KEY and CLOUDFLARE_ACCOUNT_ID |
| Cloudflare AI Gateway | Workers AI variables plus CLOUDFLARE_GATEWAY_ID |
| Vertex AI Express | GOOGLE_CLOUD_API_KEY |

For a custom OpenAI or Anthropic `--base-url`, use `PI_API_KEY`. Remote connections require HTTPS. Plain HTTP is limited to localhost or 127.0.0.1 with a port. Use `--login kimi-coding` for device authorization and `--logout kimi-coding` to remove the local grant. Saved keys and grants are plaintext files with mode 0600 under `~/.pi-lua-auth`.

Add a custom provider in `models.json`. Replace the example values with the endpoint and limits advertised by the service.

```json
{
  "providers": {
    "work": {
      "baseUrl": "https://example.org/v1",
      "api": "openai-completions",
      "apiKey": "$WORK_MODEL_KEY",
      "models": [{"id":"work-chat","contextWindow":32768,"maxTokens":4096}]
    }
  }
}
```

Set `WORK_MODEL_KEY` in your environment and select `/model work/work-chat`. Other API values include `openai-responses`, `anthropic-messages` and `google-generative-ai`. Headers and keys support environment references. When overriding built-in provider URLs, specify authentication explicitly.

### Skills and prompts

Put each skill in its own directory with a `SKILL.md` file. Discovery reads user skills from `~/.claude/skills`, `~/.agents/skills` and the agent root's `skills` directory. Trusted projects add `.claude/skills`, `.agents/skills` and `.pi/skills`. Later definitions replace earlier skills with the same name. Explicit `--skill FILE` entries take precedence.

```markdown
---
name: summarize-changes
description: Summarize a working tree before review.
---
Inspect the working tree and explain the purpose of each changed file.
Identify untested behavior. Leave the files untouched.
```

Open `/skills` to filter and insert a skill or send `/skill:summarize-changes focus on the CLI`. The agent receives a catalog of names, descriptions and paths. It can call `load_skill` for the full instructions. The parser supports simple name and description front matter, including indented descriptions. It does not implement arbitrary YAML or install dependencies.

Markdown prompt templates live in `prompts/*.md`. Use `--prompt-template FILE` to add one. Disable automatic discovery with `--no-skills` or `--no-prompt-templates`. Context files include `AGENTS.md` and `CLAUDE.md`. Use `--no-context-files` to omit them.

### Model Context Protocol

Create `mcp.json` in the agent root or a trusted project's `.pi` directory. The following examples show the expected shapes. Replace the placeholders and remove unused servers.

```json
{
  "mcpServers": {
    "local": {
      "command": "/absolute/path/to/mcp-server",
      "args": ["--stdio"],
      "cwd": "/absolute/path/to/workspace",
      "env": {"DATA_DIR": "${HOME}/data"},
      "timeoutMs": 30000
    },
    "remote": {
      "url": "https://example.org/mcp",
      "headers": {"Authorization": "Bearer ${WORK_MCP_TOKEN}"}
    }
  }
}
```

Both `mcpServers` and `servers` are accepted. Stdio launches a process with your permissions. HTTP supports JSON and SSE responses to POST requests. Use `${NAME}` in stdio environment values or HTTP headers. The client requests protocol version 2025-06-18 and supports tool pagination, calls, resource listing and reading, URI templates and prompts when advertised.

Run `/mcp` to inspect connection status and tool counts. Tool names follow `mcp__server__tool`. Exposure defaults to `direct`. Set `enabled` to false to skip a server or use `toolExposure` to disable individual tools. With an explicit `--tools` allowlist, include the full names of desired MCP tools. Servers may still start for discovery. Use `--no-tools` to skip configured MCP servers. Server-initiated sampling, interactive OAuth negotiation and legacy standalone SSE transports are outside this client’s scope.

## Sessions and automation

Sessions use plaintext JSONL v3 under the agent root's `sessions` directory, including tool results. Use one writer per file. `-c` resumes the latest session for this directory, `--session FILE` opens or creates a file and `--no-session` keeps the conversation in memory.

`/tree ID` changes branch. `/compact` summarizes earlier turns while keeping the latest turn and retaining prior entries on disk. Summaries can lose detail. `--no-auto-compact` disables automatic summaries. `--no-retry` disables transport retries. `/export copy.jsonl` preserves branches. `/import copy.jsonl` expects a compatible session from the same directory and an unused destination. Test imports with copies.

Use `--mode json` for event output or `--mode rpc` for JSONL requests and responses.

```sh
printf '%s\n' '{"id":"a","type":"get_state"}' | bald-puppy --model local --no-session --mode rpc
```

RPC includes `prompt`, `abort`, `steer`, `follow_up`, `get_messages`, `get_entries`, `get_tree`, `compact`, `new_session` and `set_model`. Tool and protocol support differ from upstream Pi.

## Lua extensions and library

Load trusted Lua code with `-e FILE`. Automatic discovery reads `extensions/*.lua` and `extensions/*/init.lua` under the agent root and trusted project configuration. `--no-extensions` skips automatic discovery. See [the Lua examples](examples/extensions) for commands, tools, events, renderers and branch state.

```lua
return function(app)
  app.options.beforeToolCall = function(info)
    if info.toolCall.name == "bash" then
      return {block=true, reason="Shell access disabled"}
    end
  end
end
```

`app:on` returns an unsubscribe function. Extensions can use `app.events.on` and `app.events.emit` to communicate. `registerProvider` accepts a supported protocol or a Lua `streamSimple` function. `registerVirtualModel` can route requests to a physical model.

With `src` on the Lua module path, `require("agent")` exposes `new`, `agentLoop`, `agentLoopContinue`, `runAgentLoop`, `runAgentLoopContinue`, `runToolCall` and `setDefaultStreamFn`. See [the implementation](src/agent.lua) for callbacks and event handling. Schema validation implements a subset of JSON Schema. Synchronous filesystem calls can block the process.

## Licensing

See [LICENSE](LICENSE) for the MIT terms and the Apache 2.0 notice for terminal portions adapted from [burpy-cli](https://github.com/toZyn/burpy-cli).
