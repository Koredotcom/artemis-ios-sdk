# Artemis Native iOS UI SDK

SwiftUI-based Artemis chat UI SDK for native iOS apps.

## Integration

### Swift Package Manager

Add this package dependency to your app's `Package.swift`, then add the `ArtemisUISDK` product to the app target in Xcode:

```swift
dependencies: [
    .package(
        url: "https://github.com/Koredotcom/artemis-ios-sdk",
        .upToNextMajor(from: "1.0.5")
    )
]
```

### UIKit project

Import only `ArtemisUISDK` in the view controller that opens chat. It exposes `SDKConfiguration`, `ConnectionConfig`, and `ChannelConfig` for the parent app:

```swift
import UIKit
import ArtemisUISDK

final class ViewController: UIViewController {
    private let configuration = SDKConfiguration(
        environment: "dev",
        connection: ConnectionConfig(
            projectId: "your-project-id",
            endpoint: "https://runtime.example.com",
            apiKey: "pk_your_public_key"
        ),
        channel: ChannelConfig(channelId: "your-channel-id")
    )

    @IBAction func tapsOnConnectBtnAction(_ sender: Any) {
         // Use the presentation method required by your integration.
        //AgentChatUI.show(in: self, configuration: configuration, title: "Support")
        AgentChatUI.present(from: self, configuration: configuration, title: "Support")
    }
}
```

Connect the action to a button and place the view controller in a `UINavigationController`. For a storyboard app, embed the initial view controller in a navigation controller; the [UIKit example](UIKitExample/ArtemisExample/ArtemisExample/ViewController.swift) wraps its root controller in `SceneDelegate.swift` instead. Replace the placeholder configuration with your project's values.

`show(in:)` pushes chat onto that navigation stack, including a tab's navigation controller. It returns `false` if there is no navigation stack or chat is already on top. The close button pops back to the previous screen. The SDK hides the navigation bar while chat is visible and restores it afterward. The tab bar is hidden by default; pass `hidesBottomBarWhenPushed: false` to keep it visible. `animated` defaults to `true`.

To open chat modally from any UIKit view controller, use:

```swift
AgentChatUI.present(from: self, configuration: configuration, title: "Support")
```

The SDK starts the chat connection when the screen appears and stops it when the screen closes. Use either Swift Package Manager or CocoaPods for a given app target.

To support **minimize and reopen**, retain a handle in the parent app and use the
handle overload. Minimize preserves the connection, draft text, selected files,
form values and survey state. Close releases those resources. The existing
configuration overloads retain their close-on-disappear behavior and show only
Close; the retained-handle overloads also show Minimize.

```swift
private lazy var chatHandle = AgentChatUI.initialize(configuration: configuration)

// Inside the host's button action:
AgentChatUI.show(in: self, handle: chatHandle, title: "Support")
// Modal: AgentChatUI.present(from: self, handle: chatHandle, title: "Support")
// SwiftUI: AgentChatUI.view(handle: chatHandle, title: "Support")
```

Register `onEvent` when creating a handle, or assign `chatHandle.onEvent` before
opening chat. The callback receives typed `ArtemisUiEvent` values on the main
actor:

```swift
private lazy var chatHandle = AgentChatUI.initialize(
    configuration: configuration,
    onEvent: { event in
        switch event {
        case .connectionChanged(let status, let detail):
            print("Connection:", status, detail ?? "")
        case .messageSent(let messageId):
            print("Message accepted:", messageId)
        case .deepLinkClicked(let url, let title, let messageId):
            print("Deep link:", url, title ?? "", messageId ?? "")
        default:
            break
        }
    }
)
```

`agent_transfer_event` frames are normalized into transcript messages for agent
messages, forms, attachments, notices, and disconnects. Delivery IDs are
deduplicated per transfer session. Lifecycle events matching the Web SDK are
available from `AgentSDK.chatEvents` as
`.agentTransferLifecycle(AgentTransferLifecycleEvent)` for connected,
transferred, and disconnected transitions.

The SDK reports `BotConnectionStatus` with reason `1` when connected and reason
`2` after a connected session disconnects, `BotClosed` with reason `3` when the
user taps Close, and `BotMinimized` with reason `4` when the user taps Minimize.
The same `onEvent` callback is available on the configuration-based
`AgentChatUI.view`, `show`, and `present` APIs.

The header's Close button sends `{"type":"end_session"}` before the chat view
closes. `chatHandle.endSession()` does the same from host code. Use
`chatHandle.close()` to release a minimized conversation without explicitly
ending its Runtime session; set `SessionConfig(endSessionOnClose: true)` if
host-driven `close()` should also end the Runtime session.

For a SwiftUI host:

```swift
NavigationStack { AgentChatUI.view(configuration: configuration) }
```

### Host view and template injection

The parent app can replace the header and footer and register message-specific
rich-content renderers. Import `SwiftUI` in the host file. Builders return
`AnyView`, so they can contain any SwiftUI view hierarchy. Add a registry property
to the host view controller or SwiftUI view:

```swift
private var templates: RichTemplateRegistry {
    var registry = RichTemplateRegistry()
    registry.register(RichTemplateRenderer(
        type: "order_card",
        matches: { message in
            (message.metadata?["template"]?.value as? String) == "order_card" ||
            (message.rawRichContent?["template"] as? String) == "order_card"
        },
        build: { message, context in
            AnyView(VStack(alignment: .leading) {
                Text("Order card")
                Button("Confirm") {
                    context.submitAction("confirm-order", "confirmed", nil, message.id)
                }
            })
        }
    ))
    return registry
}
```

Pass the registry and builders from a SwiftUI host:

```swift
NavigationStack {
    AgentChatUI.view(
        configuration: configuration,
        headerBuilder: { header in
            AnyView(HStack {
                Text(header.title)
                Spacer()
                Button("Close", action: header.onClose)
            }.padding())
        },
        footerBuilder: { footer in
            AnyView(HStack {
                TextField(footer.placeholder, text: footer.text)
                    .disabled(!footer.enabled)
                Button("Send", action: footer.onSend).disabled(!footer.canSend)
            }.padding())
        },
        templateRegistry: templates
    )
}
```

In a UIKit view controller, pass the same registry and builders to `show(in:)`
inside the button action:

```swift
AgentChatUI.show(
    in: self,
    configuration: configuration,
    title: "Support",
    headerBuilder: { header in
        AnyView(HStack {
            Text(header.title)
            Spacer()
            Button("Close", action: header.onClose)
        }.padding())
    },
    footerBuilder: { footer in
        AnyView(HStack {
            if let onAttach = footer.onAttach {
                Button("Attach", action: onAttach).disabled(!footer.enabled)
            }
            TextField(footer.placeholder, text: footer.text)
                .disabled(!footer.enabled)
                .onSubmit(footer.onSend)
            Button("Send", action: footer.onSend).disabled(!footer.canSend)
        }.padding())
    },
    templateRegistry: templates
)
```

The `templates` property is the `RichTemplateRegistry` created above. A matching
`order_card` message renders the parent app's view, and its Confirm button sends
an action through `RichTemplateContext`. `AgentChatUI.present` accepts the same
three customization arguments.

### CocoaPods

Add the published pod to the host app's `Podfile`:

```ruby
pod 'ArtemisUISDK', '1.0.5'
```

Then run `pod install` and open the generated `.xcworkspace`.

The bundle configuration form is also supported with `AgentChatUI.view(configuration: nil)` and `sdk_configurations.yaml`. The native UI includes connection status, reconnect, streaming/typing state, Markdown text, carousel cards from `richContent`, auto-scroll, disabled input while offline, and lifecycle cleanup.

### Chat dictation

The built-in iOS composer supports Runtime-backed speech-to-text. It shows a
microphone when `session_start.capabilities.chatSpeech.dictation` is enabled,
streams 16 kHz mono audio to the Runtime, shows partial text, and adds the final
transcript to the message box for review. It does not send the message
automatically. Configure Voice on the channel with the Standard pipeline and
speech credentials, as for the Web SDK. If the Runtime omits the capability,
the microphone stays hidden.

The host app must include `NSMicrophoneUsageDescription` in its `Info.plist`:

```xml
<key>NSMicrophoneUsageDescription</key>
<string>Use the microphone for chat dictation.</string>
```

Custom `ChatFooterBuilder` implementations receive `dictationAvailable`,
`dictationStatus`, `dictationPartialText`, and `dictationNotice` in
`ChatFooterContext`, along with `onStartDictation`, `onStopDictation`, and
`onCancelDictation` closures. The final transcript is appended to the bound
`text` value, so custom composers can use the same editable review flow.

### Read replies aloud (text-to-speech)

The chat can read new assistant replies aloud, with the same behavior as the
Web SDK. The feature is **off by default**. To turn it on, the parent app must
set the flag explicitly:

```swift
let configuration = SDKConfiguration(
    environment: "dev",
    connection: ConnectionConfig(projectId: "your-project-id", endpoint: "https://runtime.example.com"),
    features: FeaturesConfig(enableTextToSpeech: true)
)
```

In YAML, use `features.enable_text_to_speech: true`.

The speaker toggle appears in the chat header only when both of these are true:

- The host set `enableTextToSpeech` to `true`.
- The Runtime session advertises `session_start.capabilities.chatSpeech.readAloud`
  (Voice on the channel with the Standard pipeline and speech credentials).

The toggle starts off for each chat. When the user turns it on, each new final
assistant reply with text is read aloud, one at a time and in order; history is
never read. While a reply is read, the message shows "Speaking…" and a Stop
button. Reading stops when the user taps Stop, turns the toggle off, types in
the message box, starts dictation, minimizes or closes the chat, moves the app
to the background, receives a call, or loses the connection. Speech errors
appear in the same notice as dictation errors.

Audio is played on the `.playback` audio session category with the
`.spokenAudio` mode, which ducks other audio. The previous category is restored
when reading ends. A background audio mode is not needed.

Custom `ChatHeaderBuilder` implementations receive `readAloudAvailable`,
`readAloudEnabled`, and `onToggleReadAloud` in `ChatHeaderContext`. Hosts that
build their own UI on `AgentChatViewModel` can call `setReadAloud(_:)`,
`toggleReadAloud()`, and `stopReadAloud()`, and observe `readAloudAvailable`,
`readAloudEnabled`, and `readAloudSpeakingMessageId`.

### Voice conversation (speech-to-speech)

The user can talk to the agent and hear its replies in real time, with the same
protocol and behavior as the Web SDK's voice mode. The feature is **off by
default**. To turn it on, the parent app must set the flag explicitly:

```swift
let configuration = SDKConfiguration(
    environment: "dev",
    connection: ConnectionConfig(projectId: "your-project-id", endpoint: "https://runtime.example.com"),
    features: FeaturesConfig(enableSpeechToSpeech: true)
)
```

In YAML, use `features.enable_speech_to_speech: true`. The older
`features.enable_voice` setting does not turn this on.

The Runtime must also allow voice for the API key (`session:voice`) and have a
realtime voice provider configured for the deployment. Otherwise starting a
conversation shows "Error occurred".

`ChatUIOptions.mode` chooses what the chat offers, like the Web widget's `mode`:

| Mode | Behavior |
| --- | --- |
| `.unified` (default) | Opens in chat, with a Chat/Voice toggle under the header. |
| `.voice` | Opens in the voice panel, without the toggle. |
| `.chat` | Chat only. |

```swift
AgentChatView(configuration: configuration, uiOptions: ChatUIOptions(mode: .voice))
```

With the flag off, every mode shows chat only.

In the voice panel, the user taps the call button to start. The SDK sends
`voice_start` and waits up to 5 seconds for `voice_started`. It then streams
microphone audio as PCM16 at 24 kHz and plays the agent's replies. The Runtime
detects when the user starts and stops speaking, and cuts off a reply when the
user talks over it. The status follows the Web SDK: "Tap to start voice",
"Connecting...", "Listening...", "Processing...", "Speaking..." and
"Error occurred". The panel also shows the user's recognized words, a Mute
button (a muted microphone sends nothing), and the agent's current activity.

The conversation ends when the user taps the button again, switches to Chat,
minimizes or closes the chat, moves the app to the background, receives an
agent call, or loses the connection. Starting a conversation stops dictation and
reading aloud.

Audio uses the `.playAndRecord` category with the `.voiceChat` mode and voice
processing, so echo cancellation keeps the agent's voice out of the microphone.
The previous category is restored when the conversation ends. The host app's
`Info.plist` needs `NSMicrophoneUsageDescription`. If the user denies the
microphone, the panel asks them to allow it in Settings.

The SDK socket offers realtime voice only. The Web SDK's older client-side
pipeline mode is not ported; if a Runtime answers with `voiceMode: "pipeline"`,
the conversation stops with an error.

Hosts that build their own UI on `AgentChatViewModel` can call
`setInteractionMode(_:)`, `toggleVoiceConversation()`, `toggleVoiceMute()`, and
`stopVoiceConversation()`, and observe `voiceConversationAvailable`,
`interactionMode`, `voiceState`, `voiceTranscript`, and `voiceMuted`.

#### Voice without the UI (Socket SDK)

`AgentSDK.createVoiceClient(_:)` starts a real-time voice conversation on the
chat connection, following the Web SDK `VoiceClient`. The chat UI uses the same
client. The host app supplies the microphone and speaker as a
`VoiceAudioDevice`. Capture and playback run together, so the device should
cancel echo (on iOS, the `.voiceChat` audio session mode with voice processing).
`enableSpeechToSpeech` must be on; otherwise `start()` fails with
`VOICE_DISABLED`.

```swift
let voice = sdk.createVoiceClient(myAudioDevice)
voice.events
    .sink { event in
        switch event {
        case .stateChanged(let state, _): print("Voice: \(state)")
        case .transcription(let text, _, _): print("User: \(text)")
        case .statusUpdate(let text, _, _, _): print("Agent: \(text)")
        case .error(let error): print("Voice failed: \(error.code)")
        default: break
        }
    }
    .store(in: &cancellables)
try await voice.start()  // voice_start, then stream the microphone
voice.toggleMute()       // a muted call sends no audio
voice.stop()             // voice_stop
```

Each call carries a `voiceAttemptId` when the Runtime announces
`voiceAttemptIds`. Older Runtimes are fenced instead, so a reply from a stopped
call is never taken for a new one. If an older Runtime cannot confirm the
previous call stopped, `start()` fails with `LEGACY_VOICE_RETRY_UNAVAILABLE`
until the next connection. `start()` fails with `VOICE_START_TIMEOUT` if
`voice_started` does not arrive within 5 seconds. Only one call can run on a
connection at a time; a second client's `start()` fails with
`VOICE_CONNECTION_BUSY`. A dropped socket or a new session ends the call without
sending `voice_stop`, and the call never moves to the replacement socket. While
a call is starting or live, `sendMessage` does not refresh a stale session
(`session.stale_session_refresh_ms`), because a new socket would end the call. When
the session shows activity updates, the client also emits `statusUpdate`,
`statusClear`, and (if the activity policy allows thought summaries) `thought`
events. Voice clients are disposed with the SDK.

The lower-level `AgentSDK.sendVoiceMessage(_:)`, `voiceFrames`, and
`supportsVoiceAttemptIds()` remain available.

### Built-in rich templates

The native SDK parses and renders the following rich-content keys from
message metadata: `image`, `html`, `video`, `audio`, `file`, `list`, `kpi`,
`table`, `chart`, `form`, `progress`, `feedback`, `actions`,
`quick_replies`, channel fallback payloads, and carousel cards. Interactive
templates call the socket SDK's `submitAction`/`submitFeedback` paths.

Quick replies use content-sized tinted pills with optional circular icons and
wrap onto additional rows. Top-level assistant actions appear below the message
bubble, with wrapping outlined buttons, labeled fields, and a filled submit
button. Pending and submitted groups remain locked, with retry available after
a failed submission. These controls support iOS 15 and later.

WhatsApp, Slack, AG-UI, and Adaptive Card payloads use the WebSDK's channel
preview style: a rounded, tinted card with a channel title and a readable
summary. Structured previews collect up to three text fields, capped at 160
characters; payloads without readable text show a localized fallback description.

Host apps can still pass a `RichTemplateRegistry` for custom payloads. Register
a renderer with the same type as a built-in, for example `RichTemplateTypes.kpi`,
to suppress the default renderer and provide an app-specific one.

## Chat presentation features

The stock UI now supports these additions, using the WebSDK chat and template
behavior as the reference:

| Feature | Native behavior |
| --- | --- |
| Ordinary assistant feedback | Opt-in thumbs, an optional negative-feedback comment, acknowledgment-driven status and retry; template feedback is kept separate. |
| Timestamps | Runtime theme settings or host overrides; show/hide, above/below, interaction visibility, day-first localized dates, and locale/12/24-hour time and date formats. Only committed user/assistant messages receive timestamps. |
| Typed forms | Native date/time pickers, number/email/date/time validation, select validation and field-level errors. Date/time values retain `yyyy-MM-dd` / `HH:mm` wire formats. |
| Markdown | Native headings, nested ordered/unordered lists, fenced code, tables, blockquotes, rules, images and inline formatting. Unsafe link schemes are disabled. |
| Answered by AI | Optional attribution below completed assistant messages; hidden for human-agent messages. Enable with `FeaturesConfig(showAnsweredByAI: true)`. |
| UI strings | Host overrides and host-bundle `ArtemisChat.strings` or `Localizable.strings`, selected using the SDK locale configuration. English is the fallback; authored server prompts remain unchanged. |
| Themes | Light appearance by default, with system and dark overrides, plus Runtime font family/base size, density, background image and numeric/named bubble radius. |
| Audio | Inline play/pause, seeking, elapsed/duration display and retry. The options menu offers Download (opens the iOS share sheet) and Playback Speed (0.5×–2×). |
| Video | Embedded native controls, seeking and iOS fullscreen presentation. The options menu offers Download (opens the iOS share sheet) and Playback Speed (0.5×–2×). Add `NSPhotoLibraryAddUsageDescription` to the host `Info.plist` to include Save Video in the share sheet. |
| HTML | Allowlisted formatted HTML in a nonpersistent WebKit view, with content scripts, forms, frames and authored CSS disabled. Links open through the host URL action. |
| Thought summaries | Collapsed-by-default cards with accessible expansion and minimize/reopen state retention; existing local and Runtime visibility gates still apply. |

Configure SwiftUI or UIKit presentation with the same options:

```swift
let options = ChatUIOptions(
    enableMessageFeedback: true,
    feedbackCommentMaxLength: 500,
    appearance: .light,
    timestamps: MessageTimestampSettings(
        visibility: .interaction,
        position: .below,
        timeFormat: .twentyFourHour,
        dateFormat: .dayMonthYear
    ),
    strings: ChatStrings(localeIdentifier: "fr", overrides: [
        "Send message": "Envoyer",
        "Reconnect": "Reconnecter",
        "Answered by AI": "Réponse de l’IA",
        "Open {filename}": "Ouvrir {filename}",
        "validation.required": "Ce champ est obligatoire."
    ])
)

// SwiftUI, including the retained-handle overload:
AgentChatUI.view(configuration: configuration, uiOptions: options)
// UIKit:
AgentChatUI.present(from: self, configuration: configuration, uiOptions: options)
```

The “Answered by AI” attribution is opt-in, matching Android. Parent apps can
enable it and customize its copy directly in `SDKConfiguration`:

```swift
let configuration = SDKConfiguration(
    environment: "dev",
    connection: ConnectionConfig(projectId: "your-project-id", endpoint: "https://runtime.example.com"),
    features: FeaturesConfig(showAnsweredByAI: true),
    localization: LocalizationConfig(overrides: [
        "Answered by AI": "Generated by our assistant"
    ])
)
```

Without an override, the localized default “Answered by AI” is used. The YAML
keys are `features.show_answered_by_ai` and `localization.overrides`.

SwiftUI hosts can also use `.artemisChatOptions(options)` on an existing SDK
view. An explicit `uiOptions` argument takes precedence over that environment
modifier. Omit `timestamps` to use Runtime `messageTimestampEnabled`,
`messageTimestampVisibility`, `messageTimestampPosition`,
`messageTimestampTimeFormat` and `messageTimestampDateFormat` settings.
Interaction visibility responds to a tap/hover and the accessible Show timestamp
action. Locale and timezone formatting follow the SwiftUI environment. The
default localized date uses day, abbreviated month and year (for example,
`23 Nov 2026`) to match the Web SDK display.
Parent applications can set the complete timestamp format through
`SDKConfiguration.theme`, for example:

```swift
let configuration = SDKConfiguration(
    environment: "dev",
    connection: ConnectionConfig(
        projectId: "your-project-id",
        endpoint: "https://runtime.example.com"
    ),
    theme: ThemeConfig(
        messageTimestampFormat: "EE, MMM dd yyyy 'at' hh:mm:ss a"
    )
)
```

The same setting is available in the SDK YAML theme block as
`message_timestamp_format`.

When set, the complete pattern takes precedence over the separate date and time
style settings.

To keep phone numbers in chat text from becoming clickable links, set
`disabledNumbersHyperlink: true` in `ThemeConfig`. It defaults to `false`, so
phone numbers are linkified unless the parent application disables them. The
YAML theme key is `disabled_numbers_hyperlink`.

Supported date formats are `locale`, `mm-dd-yy`, `dd-mm-yy` and `mmm-dd-yyyy`;
supported time formats are `locale`, `12h` and `24h`. Explicit
`ChatUIOptions.timestamps` take precedence over `SDKConfiguration.theme`, which
takes precedence over Runtime `widgetConfig.theme` values.
Use `appearance: .system` to follow the host color scheme or `.dark` to force
dark appearance. Light appearance is the default and is independent of the
host app's color scheme.

Tapping Close displays a localized close/minimize confirmation by default.
Hosts can disable it through `ChatUIOptions` to close immediately:

```swift
let options = ChatUIOptions(
    closeOrMinimizePopup: CloseOrMinimizePopupConfiguration(isShow: false)
)
```

When the chat is opened with an `AgentChatHandle`, the header shows a Minimize
button. The parent app can hide it; the Close button stays:

```swift
let options = ChatUIOptions(showMinimizeButton: false)
```

Custom `ChatHeaderBuilder` implementations receive the same setting as
`ChatHeaderContext.canMinimize`.

Popup labels are supplied by the SDK's `Localizable.strings` resource and can
be localized by adding the corresponding locale resource to the SDK. English
is the default. The parent app can select a bundled language through the
configuration's `LocalizationConfig`:

```swift
localization: LocalizationConfig(
    defaultLocale: "bg",
    supportedLocales: ["en", "ar", "bg"],
    fallbackLocale: "en"
)
```

The popup follows `defaultLocale` and uses `fallbackLocale` when that locale
does not have a bundled translation.

UI string keys are the English source copy; validation keys use the
`validation.*` namespace. String overrides take precedence over the host's
`<locale>.lproj/ArtemisChat.strings`, then its configured fallback locale and
English defaults. Placeholders such as `{filename}`, `{count}` and `{max}` are
replaced without interpreting user content. Translated catalogs are supplied by
the host, as with WebSDK string overrides.

Runtime `theme` also accepts `baseFontSize` (12–32 points), `fontFamily`,
`density` (`compact`, `comfortable`, `spacious`), `backgroundImage`, and
`messageBubbleRadius` (a number or `xs`, `s`, `m`, `l`, `xl`). Media does not
autoplay; players pause on disappearance or app inactivity. URLs must use HTTP(S)
and contain no embedded credentials. HTML formatting uses a restricted native
allowlist rather than arbitrary browser documents; long HTML remains scrollable.
Thought cards do not request extra diagnostics or enable hidden thoughts. A
reasoning-only fallback requires the Runtime `includeReasonFallback` policy.

These changes are local source additions, not a published release. Live feedback
acceptance, remote media playback, and final device presentation still require
validation against the host app and Runtime.

## Build

From this directory run:

```sh
swift test
```

## Example iOS host

Open `Example/ArtemisUIExample.xcworkspace` for the native SwiftUI host after running `pod install` from `Example/`. It demonstrates a one-button launch flow, inline configuration, bundle YAML, themed chat UI, custom font injection, streaming, reconnect, Markdown, typing state, and carousel cards.

The example uses CocoaPods exclusively. Do not also add the SDK through Swift Package Manager to the same target, because that loads duplicate class implementations.

For a UIKit host, open `UIKitExample/ArtemisExample/ArtemisExample.xcodeproj` in Xcode and select the `ArtemisExample` scheme. This project uses the local Swift package. Replace the placeholder project, endpoint, API key, and channel ID in `ViewController.swift`, then run on an iOS 15+ simulator or device. The storyboard's **Connect to Artemis SDK** button calls `tapsOnConnectBtnAction(_:)`, and `SceneDelegate.swift` puts the root view controller in a navigation controller so `show(in:)` can push chat.
