# Control cloudnet with an AI client

[简体中文](mcp.md) · [Back to cloudnet](../README_EN.md)

## Connect on this Mac

1. Put cloudnet where you plan to keep it. The connection prompt uses the installed app’s path. Open the app and leave it running.
2. Press `⌘ ,`, select **AI & MCP**, and turn on **Enable local MCP**.
3. Click **Copy Prompt** next to **Connect an AI Client**. Paste it into a trusted client on the same Mac with support for local MCP servers over `stdio`.
4. Follow the client’s instructions. For manual setup, name the server `cloudnet` and choose `stdio`. Copy `command` from the prompt as a single path, even when it contains spaces. Keep the `args` entries separate and in order.
5. Reconnect and ask “What’s playing in cloudnet?” in a new conversation. Check **Connections and Activity** for connected clients and recent calls.

Keep the prompt private. It includes a local connection identifier. The bundled helper reads the key on your Mac. If you move the app or use **Reset Key**, copy a fresh prompt and update the client. Older configurations using `KUMONE_MCP_KEY` still work.

## Choose what the client can do

MCP starts off. When enabled, the default permissions let clients check playback, play or pause music, change the volume, search, read the library and recommendations, and edit the queue. These actions take effect immediately. Search and recommendations need internet access. Your personal library and cloud playlists require sign-in.

| Optional permission | Example request |
| --- | --- |
| Read listening statistics | Compare the last seven days with the previous seven. Which artists did I play most? |
| Create private playlists | Pick 15 tracks for a rainy commute. Show me the list before creating a private playlist. |
| Edit my playlists | Check my playlist for duplicate recordings. Keep live versions separate and show me the proposed changes. |

Reconnect if new tools do not appear. The server exposes 21 tools by default and 27 with all permissions enabled. cloudnet asks you to confirm playlist creation, additions, and removals. Only regular playlists you own can be edited. Clients cannot delete a playlist.

Listening reports cover only the music cloudnet logged on this Mac. Check **Settings → General → Record listening on this Mac** if a report is empty.

All connected clients share the same permissions. The connection uses a local Unix socket, but your AI client may send retrieved data to its model provider. **Recent Calls** keeps the last 50 calls in memory. Turning off MCP disconnects all clients.

## Tool behavior

- Use `search_tracks` to get track IDs. Search and list tools accept `offset` and `limit`. Calling `play` without parameters resumes playback. Pass `track_ids` to start a new queue in the current playback mode, or use `add_to_queue` to append tracks. Send up to 100 IDs per batch.
- Read `get_queue` before editing. Pass its `revision` and a complete permutation of a contiguous range of zero-based positions to `reorder_queue`. For example, `[2,0,1]` moves the third upcoming song to the front. Read the queue again after changes. Use `undo_queue_edit` with the current revision only when `can_undo` is true. Reordering is unavailable in Personal FM and AutoMix.
- `get_listening_report`, `get_top_tracks`, and `get_top_artists` default to 30 days including today. Set `days` from 1 to 366 and use `offset_days` to move the range back. For adjacent seven-day windows, use offsets 0 and 7.
- `recommend_tracks` returns daily picks and skips liked songs by default. Supply `seed_id` or set `use_history=true` with the statistics permission. Use `inspect_playlist` to review possible duplicates.
- `create_playlist`, `add_tracks_to_playlist`, and `remove_tracks_from_playlist` preview changes by default. Pass `preview=false` to ask for confirmation in cloudnet. If a connection drops or the result is unverified, read the playlist again before attempting another write.
