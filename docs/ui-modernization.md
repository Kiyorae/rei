# Native macOS Workspace

Rei uses AppKit for the application lifecycle, menus, windows, inspectors, and message composer. `AppEnvironment` supplies the shared domain state. Markdown rendering affects presentation only. Copy Text, persistence, and protocol messages preserve the original source.

## Window and Navigation

The workspace is an `NSSplitViewController` with a conversation sidebar, a transcript, and a collapsible details inspector. The sidebar fills the window height and uses the native source-list material. Toolbar tracking separators follow the actual split views. AppKit owns the glass, selection, safe areas, and saved divider positions.

Search conversations at the top of the sidebar. The table reuses each row's avatar, labels, and constraints as conversations scroll into view. Each row shows a name and one preview line. The active identity and connection status appear at the bottom. The account menu and the standard Settings command (`⌘,`) both open the settings window. Section changes preserve pending edits until the operator saves them.

Details starts collapsed. Events opens a separate resizable panel below the transcript and inspector. It preserves its filter, selection, and search when closed. The direction filter distinguishes received and sent traffic. Show All resets the direction, search, and clear marker. The Log Console opens in its own window.

## Reading and Composing

The transcript and sidebar use stable identifiers and diffable data sources. Each list finishes its active snapshot before applying another. Row reuse and summary changes preserve the selection and reading position. Loading history scrolls to the latest message. Scrolling back through history keeps that position when new messages arrive.

The transcript extends beneath the floating composer. Its bottom inset follows the composer's actual height, including quotes and attachments. The reading column and composer share an 820-point maximum width. The editor scrolls internally in a short window. Jump to Latest uses a native glass button with standard keyboard and pointer feedback.

The composer places the text view and its controls in a single system glass surface. On macOS 27 the surface responds to interaction. The existing glass appearance remains available on macOS 26. Avatars use bounded ImageIO thumbnails shared by the sidebar, messages, and inspector. Markdown measurement follows content, width, and appearance changes.

Drafts are scoped to the conversation and sending identity. A successful send clears its draft. A failed send preserves it. Reply previews show the author and original text, support keyboard accessibility, and navigate to the referenced message. Recalling a message updates its visible references. Expanding a forwarded thread updates its row height.

Discord and Feishu conversations offer **Edit Message** in the context menu for the active identity's text messages. The sheet supports multiline text. The transcript marks the saved message as edited and keeps replies attached to its original ID.

Images, animated GIFs, audio, video, and files use native attachment views. Quick Look closes with its window and releases its temporary copy after closing. Message entry, reaction feedback, and the About window's five-click logo animation respect Reduce Motion.

## Validation

`NativeChatPresentationTests` and `WorkspaceLayoutTests` exercise light and dark appearances, narrow windows, inspector restoration, snapshot replacement, reading anchors, keyboard input, and Markdown selection. The multilingual sample and input-method tests exercise mixed-script layout and marked text. To check the running workspace, launch `./script/build_and_run.sh --demo --verify` and try a reply, a reaction, a forwarded thread, and a Quick Look preview.

The transcript architecture draws on [lody-ios](https://github.com/Innei/lody-ios). The native renderer comes from [MarkdownView](https://github.com/Innei/MarkdownView).
