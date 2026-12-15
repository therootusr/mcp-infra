// Agent MCP configs, derived from mcps.yaml. scripts/render-snippets.sh
// unifies this file with the manifest and exports `claude` and `cursor` as
// JSON and `codex` as text. A manifest or name list that breaks a rule
// below fails the export, so nothing is rendered from it.
import "strings"

// Server names are JSON keys and bare TOML keys; URLs go inside TOML
// basic strings.
#Name: =~"^[A-Za-z0-9_-]+$"
#URL:  =~#"^https?://[^\s"\\]+$"#

// What this file reads from the manifest.
mcps:   close({[#Name]: {port!: int & >=1 & <=65535, ...}})
hosted: close({[#Name]: close({url!: #URL, description?: string})})

// The MCP_NAMES_ lines of env/.env.master, one KEY=VALUE per line.
_namesEnv: *"" | string @tag(names)

// Manifest name -> URL. A name in both `mcps` and `hosted` conflicts here.
_urls: {
	for name, mcp in mcps {(name): "http://127.0.0.1:\(mcp.port)/mcp"}
	for name, server in hosted {(name): server.url}
}

// MCP_NAMES_ key -> manifest name: upper case, `-` as `_`. Two names with
// one key conflict here.
_keys: {
	for name, _ in _urls {
		("MCP_NAMES_" + strings.ToUpper(strings.Replace(name, "-", "_", -1))): name
	}
}

// MCP_NAMES_ key -> its value, "" when unset. A key that matches no server
// is not allowed.
_env: close({for key, _ in _keys {(key): *"" | string}})
_env: {
	for line in strings.Split(_namesEnv, "\n")
	if line != ""
	let pair = strings.SplitN(line, "=", 2) {
		(pair[0]): pair[1]
	}
}

// Name in the agent configs -> URL. A server gets the comma-separated names
// in its MCP_NAMES_ value, or else its manifest name. Two servers given one
// name conflict here.
_servers: close({[#Name]: #URL})
_servers: {
	for key, name in _keys
	let locals = [
		if _env[key] == "" {name},
		if _env[key] != "" for local in strings.Split(_env[key], ",") {strings.TrimSpace(local)},
	]
	for local in locals {
		(local): _urls[name]
	}
}

claude: mcpServers: {for name, url in _servers {(name): {type: "http", "url": url}}}
cursor: mcpServers: {for name, url in _servers {(name): {"url": url}}}
codex: strings.Join([for name, url in _servers {"[mcp_servers.\(name)]\nurl = \"\(url)\""}], "\n\n")
