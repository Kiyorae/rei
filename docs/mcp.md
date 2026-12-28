# MCP Server

Rei includes an optional built-in **Streamable HTTP Model Context Protocol (MCP)** server so AI
coding agents (such as Claude Code, Cursor, or Antigravity) can drive your live Rei workspace while
developing and testing chatbots.

## Enable in Settings

1. Open **Rei → Settings… → MCP** (⌘,).
2. Turn on **Local MCP Server**.
3. Keep **Host** on `127.0.0.1` and **Port** on `5710` (or choose another available port).
4. Enter an **Access Token** or click **Generate** to create one. This is optional on loopback.
5. Under **Client Configuration**, click **Copy JSON**, then **Save** to start the server.
   With the default settings, Rei listens at `http://127.0.0.1:5710/mcp`.

> [!NOTE]
> The MCP server is disabled by default. Rei requires a token for non-loopback addresses.
> When you set a token, the client must send it with every request.

## Connect an MCP Client

Paste the copied JSON into your MCP client's configuration. The default configuration uses
Streamable HTTP.

```json
{
  "mcpServers": {
    "rei": {
      "url": "http://127.0.0.1:5710/mcp"
    }
  }
}
```

If you set an **Access Token**, the copied JSON includes an `Authorization` header with a
placeholder. Replace `<your-access-token>` with the token. To copy it, reopen **Settings… → MCP**
and click **Copy** beside **Access Token**.

```json
{
  "mcpServers": {
    "rei": {
      "url": "http://127.0.0.1:5710/mcp",
      "headers": {
        "Authorization": "Bearer <your-access-token>"
      }
    }
  }
}
```

## Available Tools

All mutations route through `AppEnvironment` and `PlatformService`, so changes appear immediately in
the Rei UI and emit the same protocol events to your connected bot.

| Tool | Description |
| --- | --- |
| `get_status` | Inspect protocol, connection state, active personas, selected chat, and counts |
| `connect` | Start the configured protocol session |
| `disconnect` | Stop the active protocol session |
| `list_personas` | List simulated personas with active sender, bot, and friend flags |
| `create_persona` | Create a new simulated user persona |
| `set_active_persona` | Switch the active sending identity |
| `list_conversations` | List simulated groups and conversations for the current bot |
| `create_group` | Create a new simulated group and select it in Rei |
| `send_message` | Send a text message (with optional reply and mentions) |
| `get_messages` | Read chronological message history for a conversation |
| `get_raw_events` | Inspect recent raw protocol traffic from the in-memory inspector |
