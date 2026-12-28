# Native macOS Workspace

Rei uses AppKit for the application lifecycle, menus, windows, inspectors, and message composer. `AppEnvironment` supplies the shared domain state. Markdown rendering affects presentation only. Copy Text, persistence, and protocol messages preserve the original source.

## Window and Navigation

The conversation sidebar fills the window height. Search at the top or switch the sending identity below the search field. Conversation rows show an avatar, a name, a timestamp, and up to two lines of preview text. The selection follows the conversation as the list changes. Connection status and Settings appear at the bottom.

Open Settings (`⌘,`) to switch between **Connection**, **MCP**, **Personas**, and **About** in the toolbar. Switching pages preserves pending edits. Choose **Save** on Connection, MCP, or Personas to apply them.

**Conversation Details** (`⌥⌘I`) takes the place of the transcript. Choose a section to inspect members or shared content, then use Back to return to the overview and again to return to chat. Available sections depend on the protocol and conversation.

**Raw Events** opens a resizable panel below the chat or details. It preserves its filter, selection, and search when closed. The direction filter distinguishes received and sent traffic. Show All resets the direction, search, and clear marker. The Log Console opens in its own window.

## Reading and Composing

The transcript and sidebar use stable identifiers and diffable data sources. Each list finishes its active snapshot before applying another. Row reuse and summary changes preserve the selection and reading position. Loading history scrolls to the latest message. Scrolling back through history keeps that position when new messages arrive.

The transcript scrolls beneath the transparent toolbar and floating composer. The contact background becomes more opaque on hover. Its bottom inset follows the composer's actual height, including quotes and attachments. The reading column and composer share an 820-point maximum width. The editor scrolls internally in a short window. Jump to Latest uses a native glass button with standard keyboard and pointer feedback.

The composer places the text view and its controls in a single system glass surface. On macOS 27 the surface responds to interaction. The existing glass appearance remains available on macOS 26. Avatars use bounded ImageIO thumbnails shared by the sidebar, messages, and inspector. Markdown measurement follows content, width, and appearance changes.

Drafts are scoped to the conversation and sending identity. A successful send clears its draft. A failed send preserves it. Reply previews show the author and original text, support keyboard accessibility, and navigate to the referenced message. Recalling a message updates its visible references. Expanding a forwarded thread updates its row height.

Discord and Feishu conversations offer **Edit Message** in the context menu for the active identity's text messages. The sheet supports multiline text. The transcript marks the saved message as edited and keeps replies attached to its original ID.

Images, animated GIFs, audio, video, and files use native attachment views. Quick Look closes with its window and releases its temporary copy after closing. Message entry, reaction feedback, and the About window's five-click logo animation respect Reduce Motion.

## Validation

`NativeChatPresentationTests` and `WorkspaceLayoutTests` exercise light and dark appearances, narrow windows, inspector restoration, snapshot replacement, reading anchors, keyboard input, and Markdown selection. The multilingual sample and input-method tests exercise mixed-script layout and marked text. To check the running workspace, launch `./script/build_and_run.sh --demo --verify` and try a reply, a reaction, a forwarded thread, and a Quick Look preview.

The transcript architecture draws on [lody-ios](https://github.com/Innei/lody-ios). The native renderer comes from [MarkdownView](https://github.com/Innei/MarkdownView).
