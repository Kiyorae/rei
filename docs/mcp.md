# MCP Server

Rei includes an optional built-in **Streamable HTTP Model Context Protocol (MCP)** server so AI
coding agents (such as Claude Code, Cursor, or Antigravity) can drive your live Rei workspace while
developing and testing chatbots.

## Enable in Settings

1. Open **Rei → Settings… → MCP** (⌘,).
2. Turn on **Enable MCP Server**.
3. Keep **Host** on `127.0.0.1` and **Port** on `5710` (or choose another available port).
4. Optionally set an **Access Token** (required as `Authorization: Bearer <token>` on every request).
5. Click **Save**. Rei starts listening at `http://127.0.0.1:5710/mcp`.

> [!NOTE]
> The MCP server is disabled by default. Leaving **Access Token** empty is only intended for
> loopback (`127.0.0.1`). Set a strong token before binding to a non-loopback address.

## Connect an MCP Client

Configure your MCP client with the Streamable HTTP endpoint:

```json
{
  "mcpServers": {
    "rei": {
      "url": "http://127.0.0.1:5710/mcp"
    }
  }
}
```

If you configured an **Access Token**, add an `Authorization` header:

```json
{
  "mcpServers": {
    "rei": {
      "url": "http://127.0.0.1:5710/mcp",
      "headers": {
        "Authorization": "Bearer YOUR_TOKEN"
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
