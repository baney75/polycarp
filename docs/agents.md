# Agents: one MCP gateway

`polycarp agent` is one MCP server for every assistant you use: Grok Bot, Claude Code and Codex on this Mac, Grok Bot on your other devices, and the web assistants (claude.ai, ChatGPT, grok.com). Each one gets the scopes you choose and nothing more.

Behind it are the same tools Polycarp already has:

| Tools | Scope | What they do |
| --- | --- | --- |
| `theme_*` | read to look, act to change | Everything `polycarp mcp` does |
| `defaults_get`, `defaults_candidates` | read | Which app does each job in Polycarp, and the installed ones that can ([default-apps.md](../spaces/docs/default-apps.md)) |
| `defaults_set`, `defaults_reset` | act | Choose the app Polycarp opens for a job. Never macOS's own default: only a person's click in Settings changes that |
| `keys_list` | read | Every Polycarp keyboard shortcut, from the same table as [keys.md](keys.md) |
| `tiling_status`, `tiling_run` | read to look, act to change | [Window tiling](tiling.md): how it stands, and one command at a time |
| `files_*` | files | Everything `polycarp files mcp` does |
| `edits_page` | files | Read the page you shared from the browser's Page edits |
| `browser_tabs` | browser:read | Your open tabs' titles and addresses, without the query or fragment, while "Let agents see my tabs" is on in Settings |
| `app_status`, `app_items`, `app_settings`, `workspace_agent_status` | read | Ask the running app what it tracks and how it is set. `app_items` never lists a browser tab: tabs are `browser_tabs`'s |
| `app_setting_set`, `app_focus`, `workspace_agent_set`, `workspace_agent_move`, `workspace_switch`, `launcher_open` | act | Change a setting, bring a window forward, run the agent workspace, switch workspaces, open the launcher |

An assistant sees only the tools its scopes allow. App tools talk to the running app over the same socket `polycarp-spaces` uses, and every change they make is logged in the app with the client's name and id. No tool opens a terminal, types into one, or changes how the app updates.

## Customize the Mac app

Read `app_settings` on the running app to discover its [stored choices](../spaces/spec/themes.md#additional-mac-appearance-settings).
Save each value before changing it. For example, to change just workspace 3, send
`{"name":"appearance.workspace-3","value":"#597B63"}` to `app_setting_set`.
Read it back with `app_settings` and the same name. To undo, check for intervening edits and write back the original
string, including `inherit` if there was no override. Verify the restored value. Changes are one setting at a time.
Use `appearance.theme-wallpaper` only if asked to change desktop pictures on all displays. Check the pictures separately.

## Routes

| Route | How to reach it | Who uses it |
| --- | --- | --- |
| Local stdio | `polycarp agent serve --stdio` | Claude Code, Codex, Grok Bot and Local Studio on this Mac |
| Local HTTP | `http://127.0.0.1:41772/mcp` | Any client on this Mac that speaks Streamable HTTP |
| Tailnet | `http://<this-mac>.<tailnet>.ts.net:41772/mcp`, with `serve --tailnet` | Grok Bot and other clients on your own devices |
| Your Cloudflare tunnel | `https://<your host>/mcp` | Web assistants |
| Tailscale Serve | `https://<this-mac>.<tailnet>.ts.net:8443/mcp` | Your own devices over HTTPS |
| Tailscale Funnel | the same address, public | Web assistants |

The HTTP server listens on loopback only. `--bind` takes 127.0.0.1 or ::1 and refuses anything else, including 0.0.0.0, a LAN address and a Tailscale address. The tailnet listener is separate: it binds this device's Tailscale addresses only and asks Tailscale who each caller is before it reads a byte.

Every install has local MCP, the tailnet and bring-your-own tunnel (Cloudflare or Tailscale); there is no hosted tunnel.

## Connecting each assistant

`polycarp agent connect <client>` prints the exact steps. It never prints a token.

- **Claude Code**: `claude mcp add --scope user polycarp -- <polycarp> agent serve --stdio`. `connect claude-code --run` runs it for you.
- **Codex**: a `[mcp_servers.polycarp]` entry in `~/.codex/config.toml` (or `$CODEX_HOME`). `connect codex --write` adds it and keeps the rest of the file; it refuses a file that isn't valid TOML, and an existing `polycarp` entry that says something else.
- **Grok Bot on this Mac**: the same stdio entry in `~/.grok/config.toml`. Check it with `grok mcp doctor polycarp`.
- **Grok Bot on another device**: `connect grokbot --tailnet` gives a `url` and `headers` entry for its `~/.grok/config.toml`, and the `token create` command for the token it needs.
- **claude.ai**: Settings > Connectors > Add custom connector, with the tunnel's `/mcp` address. Leave the OAuth client fields empty.
- **ChatGPT**: turn on Developer mode under Settings > Apps & Connectors > Advanced settings, then Create a connector with the address and OAuth.
- **grok.com**: Connectors > New Connector > Custom, with the address and OAuth.

Web assistants run in their makers' clouds, so they need a public address: your Cloudflare tunnel or Tailscale Funnel. Tailscale Serve reaches only your own devices.

## Local Studio

Local Studio's own agent, Eukhe, can drive Polycarp on a model that runs on this Mac. Polycarp ships a Local Studio plugin in `plugins/polycarp`: a manifest, a skill written for small models (1.7B to 24B), a `/desk` command, and `bin/polycarp-mcp`, which finds the `polycarp` command and runs `polycarp agent serve --stdio`.

1. Install it: `polycarp install --local-studio`. The plugin goes in `$LOCAL_STUDIO_DATA_DIR/plugins/polycarp`, or `~/.local-studio/plugins/polycarp`. Running it again replaces the folder with the same files.
2. Grant it: the install runs `local-studio plugin grant polycarp mcp-server` when Local Studio's command is on your PATH. If it is not, the install prints that command for you to run. Local Studio then adds the server to `~/.eukhe/settings.json` as `plugin-polycarp`.
3. Remove it: `polycarp install --local-studio --uninstall` revokes the grant and removes the folder.

The local agent gets the stdio route, so it has every scope: it can list your windows and workspaces, bring a window forward, switch workspaces, open the launcher, read and set surfaces (the bar, the desktop paper), switch the theme and search your files. Its skill tells it to ask before it deletes or sends anything, but that is advice to the model, not a lock: a page title or file it reads could try to talk it into a change, so give a local agent only the tasks you would give any agent with these tools.

To make a local model the default, set Eukhe's `defaultProvider` and `defaultModel` in `~/.eukhe/settings.json`, to the provider and model id of a local model as they appear in Eukhe's `models.json`. Every new Local Studio thread then starts on that model with Polycarp's tools. The launcher offers Eukhe as a terminal agent too ("eukhe"), when Local Studio is in `/Applications`.

## Scopes

| Scope | Lets a client |
| --- | --- |
| read | List tools, read themes, ask the app what it tracks and how it is set |
| files | Search, fetch and send your files across your devices, and read a page you share from the browser |
| act | Change themes and settings, move windows to the agent workspace, switch workspaces, open the launcher |
| contacts | Reserved for the contacts feature; no tool uses it yet |
| browser:read | List your open browser tabs' titles and addresses without their query or fragment (`browser_tabs`), only while "Let agents see my tabs" is on in Polycarp's Settings, which is off until you turn it on. Never a page's text, a private window or a click |

There is no wildcard, and no scope implies another. stdio has every scope, because it is your own process; `browser_tabs` still answers it only while the Settings switch is on.

## Approving a web assistant

1. The assistant registers itself (dynamic client registration) and opens Polycarp's sign-in page in your browser.
2. The page shows a code like `ABCD-EFGH`, the assistant's name and the scopes it asks for (read when it asks for none). It never asks you to click Allow: a web page can't approve anything.
3. On this Mac, run `polycarp agent approve ABCD-EFGH` with the code from that page. Add `--scopes read,files,act` to grant more or less than it asked for. A plain `approve` never grants `browser:read`: name it in `--scopes` to give it. `polycarp agent deny ABCD-EFGH` says no. `approve` prints the client id, how the request came (this machine or the public tunnel) and the host its code goes to; check them.
4. The page goes on by itself and returns the assistant to its own site with a one-time code.

Approve only a code you read on a page in your own browser, for a connection you started. The code is shown nowhere else: `polycarp agent approve` with no code, `polycarp agent doctor`, the `serve` log and `agent/approvals.json` (for the app to show) list each waiting connection by client id, registration time, the host its code goes to and how it came, never by code. A connection that came through the public tunnel and sends its code anywhere but https on claude.ai, claude.com, chatgpt.com, grok.com or x.ai is marked unverified (a loopback address counts only for a connection from this machine: through the tunnel it is the visitor's own machine), and approving it takes `polycarp agent approve <code> --unverified`. The name a connector registers is whatever it typed, so it proves nothing. The request expires in ten minutes. Every authorization needs your approval, including a returning assistant whose refresh token ran out. Each approval is your current word on that connector: approving it again with fewer scopes ends every grant and unused code it holds with more, and an earlier yes still waiting on its page gets no more than the latest one allows.

The OAuth server takes PKCE S256 only, an exact match of a registered redirect address, and a `state` it sends back unchanged; a `nonce` comes back in the token response. Redirect addresses must be one of claude.ai's, claude.com's, ChatGPT's or grok.com's callbacks, a loopback address, or one you add to `extra_redirects` in `agent/agent.toml`. Codes last five minutes and work once. Access tokens last an hour. Refresh tokens last 30 days and rotate on every use.

## Local tokens, clients and revocation

```sh
polycarp agent token create --name grokbot --scopes read,act
polycarp agent clients
polycarp agent revoke <id>
```

`token create` prints the token once; only its SHA-256 is kept. A local token works on loopback and the tailnet. Add `--remote` to let it through a tunnel too.

`clients` lists every connector and token with its scopes and last use. `revoke` takes effect on the next request: a revoked connector loses every grant, code and waiting request, and must register again.

## Tunnels

```sh
polycarp agent tunnel cloudflare --hostname agent.example.com
polycarp agent tunnel tailscale [--public]
polycarp agent tunnel status
polycarp agent tunnel off
polycarp agent service install [--tunnel] [--tailnet]
```

`tunnel cloudflare` uses your own `cloudflared` and your own Cloudflare account. Sign in first with `cloudflared tunnel login`; Polycarp checks only that the sign-in happened and never asks for or stores an API key. It makes (or reuses) a named tunnel, routes the host name to it, and writes the tunnel's config to `agent/cloudflared.yml`. It won't overwrite a DNS record that already exists. `tunnel off` removes the config and prints the `cloudflared tunnel delete` command; deleting the tunnel from your account is your call.

`tunnel tailscale` runs Tailscale Serve on port 8443 to the gateway. `--public` uses Funnel instead and prints a warning: the sign-in pages become public, though only a connector you approved, or a `--remote` token, can call a tool. Tailnet Lock refuses Funnel; the command says so. It won't replace something else already served on port 8443.

Each tunnel command takes `--dry-run` to print what it would run. `POLYCARP_CLOUDFLARED` sets the `cloudflared` command, and `POLYCARP_TAILSCALE` the `tailscale` one; each passes the same check as every tool Polycarp runs.

`service install` writes a user-level unit (a launchd agent, a systemd user unit or a Scheduled Task) and prints the command that starts it. With `--tunnel` it runs `polycarp agent tunnel run`, which starts cloudflared. Tailscale needs no unit; it keeps Serve and Funnel itself.

## Doctor and fix

`polycarp agent doctor` says whether the gateway answers, whether its files are private, which tunnel is set up, which units are written and loaded, what is waiting for approval, and whether the app is running, with the step that fixes each problem. `--json` gives the same as data. `polycarp agent fix` does only the safe steps: make the folder and its files private again, and restart a loaded unit that stopped answering.

## Where the state lives

Everything is under `agent/` in Polycarp's config folder. The folder is 0700 and every file is 0600, written whole and renamed into place:

| File | Holds |
| --- | --- |
| `auth.json` | Clients, hashed tokens, codes and waiting requests. Every secret is a SHA-256 hash |
| `agent.toml` | Your settings: `port`, `tailnet`, `allow_devices`, `extra_redirects` |
| `tunnel.json` | The tunnel a tunnel command set up |
| `cloudflared.yml` | The Cloudflare tunnel's config (cloudflared's credentials stay in `~/.cloudflared`) |
| `approvals.json` | What is waiting for approval, for the app to show |

## Extension points

Surfaces and contacts add their tools by implementing `Provider` in `cli/src/agent/gateway.rs` and listing it in `extensions()`. The gateway sets the rules: a surfaces tool needs read or act, every contacts tool needs contacts, and no extension can replace a built-in tool.

## Threat model

### What a stolen token can do

- **An access token** (from a web connector) can call the tools its scopes allow, through any route, for at most an hour. It can't mint new tokens. With read only, it can read themes, app settings, and the titles of your windows and terminals. With files, it can search your files on every device, fetch or send one, and read a page you share from the browser. With act, it can change settings and themes and move windows to the agent workspace. With browser:read, while "Let agents see my tabs" is on, it can list your open tabs' titles and addresses (never the query, a page's text or a private window).
- **A refresh token** can get new access tokens with the same or fewer scopes for up to 30 days. The first time it is used, the old one is spent. If the thief and the real client both use it, the second use ends the whole grant for both, and the client must be approved again.
- **A local token** can do what its scopes allow, until you revoke it. Unless it was made with `--remote`, it works only on loopback and the tailnet, so a copy that leaks off your devices is useless through a tunnel.
- **An authorization code** is useless without the PKCE verifier, which never leaves the client. One wrong verifier burns the code, and a code used twice ends the grant it made.
- None of them can approve a client, widen their own scopes, open a terminal, type into a window, read `auth.json`, or change how Polycarp updates.

`polycarp agent revoke <id>` ends any of them on the next request.

### What a malicious web page can't do

- **Call a tool.** A request from a web page (it carries `Origin`, or `Sec-Fetch-Site` other than `none`) can reach only the public metadata and the approval page. `/mcp`, `/token`, `/register` and `/revoke` refuse it, and no response carries CORS headers, so the page can't read an answer either.
- **Rebind DNS.** Every request must name this server in its Host header: a loopback name, the host of the tunnel that is set up, or (on the tailnet) this device's own name or address. A page on `evil.example` that rebinds its name to 127.0.0.1 still sends `Host: evil.example` and is refused.
- **Forge a request.** Browsers mark a cross-site post with `Origin`, so a form a page submits to `/token` or `/mcp` is refused before it is read. `/mcp` also takes only `application/json` and a bearer header, which a page can't send cross-site without a CORS preflight, and none is ever answered. No cookie is ever set, so there is nothing for a page to ride on.
- **Approve itself.** Approval happens only on this Mac, at the command line. The approval page has no buttons, no forms and no scripts (`Content-Security-Policy: default-src 'none'`), and it can't be framed.
- **Divert a code to an address it didn't register.** A code goes only to a redirect address the client registered, matched exactly, and registration accepts only the known assistants' callbacks, loopback, or ones you added.

That last rule does not stop a visitor to a public tunnel from starting a connection of their own under an assistant's name, from their own browser, and waiting for you to approve it by mistake. What stops it is that you approve with a code only that visitor's page shows: no list, log or file here carries the code. A request that came through the tunnel and sends its code to a host that isn't an assistant's own also needs `--unverified`. A visitor who uses a real assistant's callback (their own claude.ai account, say) is still only one approval away, so never approve a code you didn't read on your own screen.

### Other users and devices

- Another user on this Mac can't read the state: the folder is 0700. A process running as you can; that is outside what Polycarp can defend.
- Another person's device on your tailnet, a tagged device, or one outside `allow_devices` is refused by whois before the request is read. Your own device still needs a token.
- Through a public tunnel, anyone can reach the sign-in pages and register a client. Registration is rate-limited and capped, and a registered client gets nothing until you approve it here.
- A tunnel connects to the gateway from this machine, so the gateway never treats a request as local because of its Host header or its peer address alone. A request carrying a tunnel's forwarding headers (`Cf-Connecting-Ip`, `Cf-Ray`, `X-Forwarded-For`, `X-Forwarded-Host`, `X-Real-Ip`, `Forwarded`, `Tailscale-Funnel-Request`, `Tailscale-User-Login`) is the tunnel's even when it names `127.0.0.1`: a local token is refused there, and with no tunnel set up the request is refused.

### Not built yet

- An approval prompt in the app itself. Until then the app can read `agent/approvals.json`, and `serve` logs each waiting connection by client id and redirect host, without its code.
