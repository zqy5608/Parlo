import AVFoundation
import ParloKit
import SwiftData
import SwiftUI

/// Picks the provider and model one media feature uses.
private struct MediaModelSection: View {
    let service: MediaService
    let footer: Text

    @Query(sort: \Provider.createdAt) private var providers: [Provider]
    @AppStorage private var providerID: String
    @AppStorage private var model: String

    init(service: MediaService, footer: Text) {
        self.service = service
        self.footer = footer
        _providerID = AppStorage(wrappedValue: "", service.providerKey)
        _model = AppStorage(wrappedValue: "", service.modelKey)
    }

    private var eligible: [Provider] { providers.filter { service.accepts($0.kind) } }

    var body: some View {
        Section {
            Picker("Provider", selection: $providerID) {
                Text("None").tag("")
                ForEach(eligible) { provider in
                    Text(verbatim: provider.name).tag(provider.id.uuidString)
                }
            }
            LabeledContent("Model") {
                TextField("Model", text: $model, prompt: Text(verbatim: service.defaultModel.isEmpty ? "model-id" : service.defaultModel))
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            if let provider = eligible.first(where: { $0.id.uuidString == providerID }), !provider.modelIDs.isEmpty {
                Menu("Choose from the Provider’s Models") {
                    ForEach(provider.modelIDs, id: \.self) { id in
                        Button(id) { model = id }
                    }
                }
            }
        } header: {
            Text("Model")
        } footer: {
            footer
        }
    }
}

struct ImageGenerationSettingsView: View {
    @AppStorage(MediaSettings.imageSizeKey) private var size = ""

    var body: some View {
        Form {
            MediaModelSection(
                service: .imageGeneration,
                footer: Text("Chats with Image Generation switched on in the tools menu draw with this model, through the provider’s images endpoint (OpenAI style). Models that draw in their replies, such as Gemini image models, need no setup.")
            )
            Section {
                Picker("Size", selection: $size) {
                    Text("Model Default").tag("")
                    Text(verbatim: "1024 × 1024").tag("1024x1024")
                    Text(verbatim: "1536 × 1024").tag("1536x1024")
                    Text(verbatim: "1024 × 1536").tag("1024x1536")
                }
            } footer: {
                Text("Used when the model doesn’t ask for a size.")
            }
        }
        .navigationTitle("Image Generation")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SpeechSettingsView: View {
    @AppStorage(MediaSettings.speechEngineKey) private var engine = SpeechEngine.system.rawValue
    @AppStorage(MediaSettings.systemVoiceKey) private var systemVoice = ""
    @AppStorage(MediaSettings.speechRateKey) private var rate = 1.0
    @AppStorage(MediaSettings.cloudVoiceKey) private var cloudVoice = "alloy"
    @Environment(\.modelContext) private var modelContext

    private var voices: [AVSpeechSynthesisVoice] {
        let languages = Set(Locale.preferredLanguages.map { Locale.Language(identifier: $0).languageCode?.identifier ?? "" } + ["en"])
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { languages.contains(Locale.Language(identifier: $0.language).languageCode?.identifier ?? "") }
            .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
    }

    var body: some View {
        Form {
            Section {
                Picker("Voice Engine", selection: $engine) {
                    Text("System Voice").tag(SpeechEngine.system.rawValue)
                    Text("Cloud Model").tag(SpeechEngine.cloud.rawValue)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Read Aloud under a reply reads it with this voice.")
            }

            if engine == SpeechEngine.system.rawValue {
                Section {
                    Picker("Voice", selection: $systemVoice) {
                        Text("Match the Reply’s Language").tag("")
                        ForEach(voices, id: \.identifier) { voice in
                            Text(verbatim: "\(voice.name) (\(Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language))")
                                .tag(voice.identifier)
                        }
                    }
                    LabeledContent("Speed") {
                        Slider(value: $rate, in: 0.5...2, step: 0.1)
                            .frame(maxWidth: 200)
                    }
                } footer: {
                    Text("More natural voices can be downloaded in the Settings app under Accessibility › Spoken Content › Voices.")
                }
            } else {
                MediaModelSection(service: .speech, footer: Text("Uses the provider’s speech endpoint (OpenAI style)."))
                Section {
                    TextField("Voice", text: $cloudVoice, prompt: Text(verbatim: "alloy"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Voice")
                } footer: {
                    Text("For example alloy, ash, coral, nova or shimmer.")
                }
            }

            Section {
                Button("Play a Sample") {
                    SpeechPlayer.shared.speak(String(localized: "Hello! This is how replies will sound."), id: UUID(), context: modelContext)
                }
            }
        }
        .navigationTitle("Read Aloud")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TranscriptionSettingsView: View {
    @AppStorage(MediaSettings.transcriptionEngineKey) private var engine = TranscriptionEngine.onDevice.rawValue

    var body: some View {
        Form {
            Section {
                Picker("Recognition", selection: $engine) {
                    Text("On Device").tag(TranscriptionEngine.onDevice.rawValue)
                    Text("Cloud Model").tag(TranscriptionEngine.cloud.rawValue)
                }
                .pickerStyle(.segmented)
            } footer: {
                if engine == TranscriptionEngine.onDevice.rawValue {
                    Text("Your voice is turned into text on this device in your preferred language. The language model downloads the first time you use it.")
                } else {
                    Text("Your recording is sent to the provider’s transcription endpoint (OpenAI style).")
                }
            }
            if engine == TranscriptionEngine.cloud.rawValue {
                MediaModelSection(service: .transcription, footer: Text("For example gpt-4o-mini-transcribe or whisper-1."))
            }
        }
        .navigationTitle("Voice Input")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TranslationSettingsView: View {
    @AppStorage(MediaSettings.translationEngineKey) private var engine = TranslationEngine.system.rawValue
    @AppStorage(MediaSettings.translationTargetKey) private var target = ""

    var body: some View {
        Form {
            Section {
                Picker("Translate Into", selection: $target) {
                    Text("My Language").tag("")
                    ForEach(ModelTranslator.targetLanguages, id: \.self) { code in
                        Text(verbatim: Locale.current.localizedString(forIdentifier: code) ?? code).tag(code)
                    }
                }
            }
            Section {
                Picker("Translator", selection: $engine) {
                    Text("System").tag(TranslationEngine.system.rawValue)
                    Text("Model").tag(TranslationEngine.model.rawValue)
                }
                .pickerStyle(.segmented)
            } footer: {
                if engine == TranslationEngine.system.rawValue {
                    Text("Apple’s translation runs on this device. You may be asked to download languages the first time.")
                } else {
                    Text("A model translates and keeps Markdown, code and formulas intact.")
                }
            }
            if engine == TranslationEngine.model.rawValue {
                MediaModelSection(service: .translation, footer: Text("A fast, inexpensive model works well."))
            }
        }
        .navigationTitle("Translation")
        .navigationBarTitleDisplayMode(.inline)
    }
}
