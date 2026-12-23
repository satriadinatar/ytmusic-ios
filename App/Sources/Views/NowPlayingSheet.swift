import AVKit
import SwiftUI
import YTMCore

struct NowPlayingSheet: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.dismiss) private var dismiss

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0
    @State private var showQueue = false
    @State private var showRadioTuner = false
    @State private var showLyrics: Bool

    init(initialShowLyrics: Bool = false) {
        _showLyrics = State(initialValue: initialShowLyrics)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                // Lightweight ambient gradient tinted by current track artwork (no heavy live blur)
                LinearGradient(
                    colors: [
                        player.currentAccentColor.opacity(0.85),
                        player.currentAccentColor.opacity(0.32),
                        Color(red: 0.05, green: 0.05, blue: 0.07),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.6), value: player.currentAccentColor)

                VStack(spacing: 18) {
                    if let track = player.currentTrack {
                        if showLyrics {
                            LyricsView()
                                .frame(maxHeight: 350)
                        } else {
                            Spacer(minLength: 4)

                            AsyncImage(url: track.artworkURL) { phase in
                                switch phase {
                                case .success(let image):
                                    image
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                default:
                                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                                        .fill(Color.white.opacity(0.10))
                                        .overlay {
                                            Image(systemName: "music.note")
                                                .font(.system(size: 56))
                                                .foregroundStyle(.white.opacity(0.65))
                                        }
                                }
                            }
                            .frame(width: 288, height: 288)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                            }
                            .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
                            .scaleEffect(player.isPlaying ? 1.0 : 0.91)
                            .animation(.spring(response: 0.42, dampingFraction: 0.74), value: player.isPlaying)
                        }

                        // Track metadata + Like button
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(track.title)
                                        .font(.title3.weight(.bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                    if track.isExplicit {
                                        Text("E")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                                    }
                                }

                                Text(track.album.map { "\(track.artist) • \($0)" } ?? track.artist)
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            Button {
                                player.toggleLikeCurrentTrack()
                            } label: {
                                Image(systemName: player.isCurrentTrackLiked ? "heart.fill" : "heart")
                                    .font(.title2)
                                    .foregroundStyle(player.isCurrentTrackLiked ? Color.red : Color.white.opacity(0.75))
                                    .symbolEffect(.bounce, value: player.isCurrentTrackLiked)
                            }
                            .disabled(player.isTogglingLike)
                            .sensoryFeedback(.impact(weight: .medium), trigger: player.isCurrentTrackLiked)
                            .accessibilityLabel(player.isCurrentTrackLiked ? "Unlike song" : "Like song")
                        }
                        .padding(.horizontal, 24)

                        // Scrubber
                        VStack(spacing: 4) {
                            Slider(
                                value: Binding(
                                    get: { isScrubbing ? scrubTime : player.currentTime },
                                    set: { scrubTime = $0 }
                                ),
                                in: 0...max(player.duration, 1)
                            ) { editing in
                                isScrubbing = editing
                                if !editing {
                                    player.seek(to: scrubTime)
                                }
                            }
                            .tint(.white)

                            HStack {
                                Text(formatTime(isScrubbing ? scrubTime : player.currentTime))
                                Spacer()
                                Text(formatTime(player.duration))
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                        }
                        .padding(.horizontal, 24)

                        // Transport controls
                        HStack(spacing: 30) {
                            Button {
                                player.cycleShuffleMode()
                            } label: {
                                Image(systemName: shuffleIcon)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(shuffleTint)
                            }
                            .sensoryFeedback(.impact(weight: .light), trigger: player.shuffleMode)
                            .accessibilityLabel("Shuffle mode: \(player.shuffleMode.displayName)")

                            Button {
                                player.playPrevious()
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.title2)
                                    .foregroundStyle(.white)
                            }
                            .disabled(!player.hasPrevious)
                            .opacity(player.hasPrevious ? 1 : 0.35)

                            Button {
                                player.togglePlayPause()
                            } label: {
                                if player.isLoadingStream {
                                    ProgressView()
                                        .tint(.white)
                                        .controlSize(.large)
                                        .frame(width: 64, height: 64)
                                } else {
                                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                        .font(.system(size: 64))
                                        .foregroundStyle(.white)
                                        .contentTransition(.symbolEffect(.replace))
                                }
                            }
                            .sensoryFeedback(.impact(weight: .medium), trigger: player.isPlaying)

                            Button {
                                player.playNext(manual: true)
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.title2)
                                    .foregroundStyle(.white)
                            }
                            .disabled(!player.hasNext)
                            .opacity(player.hasNext ? 1 : 0.35)

                            Button {
                                player.cycleRepeatMode()
                            } label: {
                                Image(systemName: repeatIcon)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(player.repeatMode == .off ? Color.white.opacity(0.7) : Color.blue)
                            }
                        }

                        if let error = player.errorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal)
                        }

                        // Bottom action dock: Lyrics, Smart Shuffle, AirPlay/Bluetooth Route, Queue
                        HStack(spacing: 10) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.22)) {
                                    showLyrics.toggle()
                                }
                            } label: {
                                Label("Lyrics", systemImage: "quote.bubble")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        showLyrics ? Color.blue.opacity(0.85) : Color.white.opacity(0.12),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)

                            Button {
                                showRadioTuner = true
                            } label: {
                                Group {
                                    if player.isLoadingSmartShuffle {
                                        ProgressView()
                                            .tint(.white)
                                            .controlSize(.small)
                                    } else {
                                        Label(
                                            player.activeRadioChipTitle ?? (player.isSmartShuffle ? "Smart" : "Radio"),
                                            systemImage: "sparkles"
                                        )
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    (player.isSmartShuffle || player.activeRadioChipTitle != nil)
                                        ? Color.blue.opacity(0.85)
                                        : Color.white.opacity(0.12),
                                    in: Capsule()
                                )
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)

                            AudioRoutePickerButton()
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.12), in: Circle())

                            Button {
                                showQueue = true
                            } label: {
                                Label("Queue (\(player.queue.count))", systemImage: "list.bullet")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(Color.white.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer(minLength: 4)
                    } else {
                        ContentUnavailableView("Nothing Playing", systemImage: "music.note")
                    }
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Menu {
                        if player.sleepTimerEndDate != nil {
                            Button(role: .destructive) {
                                player.cancelSleepTimer()
                            } label: {
                                Label("Cancel Sleep Timer", systemImage: "moon.zzz")
                            }
                        }
                        ForEach([15, 30, 45, 60], id: \.self) { mins in
                            Button("\(mins) minutes") {
                                player.setSleepTimer(minutes: mins)
                            }
                        }
                    } label: {
                        Image(systemName: player.sleepTimerEndDate != nil ? "moon.zzz.fill" : "moon.zzz")
                            .foregroundStyle(player.sleepTimerEndDate != nil ? Color.blue : Color.white.opacity(0.8))
                    }
                    .accessibilityLabel("Sleep Timer")

                    if let track = player.currentTrack {
                        if downloads.isDownloading(track.id) {
                            ProgressView()
                                .tint(.white)
                                .controlSize(.small)
                        } else if downloads.isDownloaded(track.id) {
                            Button {
                                downloads.remove(videoId: track.id)
                            } label: {
                                Image(systemName: "arrow.down.circle.fill")
                                    .foregroundStyle(.blue)
                            }
                            .accessibilityLabel("Remove Offline Download")
                        } else {
                            Button {
                                downloads.download(track: track)
                            } label: {
                                Image(systemName: "arrow.down.circle")
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                            .accessibilityLabel("Download for Offline")
                        }
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .sheet(isPresented: $showQueue) {
                UpNextQueueSheet(onSelectTrack: { index in
                    player.playTrack(at: index)
                    showQueue = false
                })
            }
            .sheet(isPresented: $showRadioTuner) {
                RadioTunerSheet()
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private var shuffleIcon: String {
        switch player.shuffleMode {
        case .off, .smartSpread: return "shuffle"
        case .roulette: return "dice.fill"
        }
    }

    private var shuffleTint: Color {
        switch player.shuffleMode {
        case .off: return Color.white.opacity(0.7)
        case .smartSpread: return Color.blue
        case .roulette: return Color.orange
        }
    }

    private var repeatIcon: String {
        switch player.repeatMode {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

/// Native iOS AirPlay / Bluetooth output picker (`AVRoutePickerView`).
private struct AudioRoutePickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = .systemBlue
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Dedicated, polished Up Next sheet with unique queue-item IDs, reliable Edit/Reorder inside sheets,
/// auto-scroll to the active song, and artwork thumbnails.
private struct UpNextQueueSheet: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var editMode: EditMode = .inactive
    let onSelectTrack: (Int) -> Void

    var body: some View {
        let items = player.queueItems
        let activeIndex = player.currentIndex

        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, queueItem in
                        let item = queueItem.track
                        let isCurrent = activeIndex == index

                        HStack(spacing: 12) {
                            AsyncImage(url: item.artworkURL) { phase in
                                switch phase {
                                case .success(let image):
                                    image
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                default:
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.white.opacity(0.10))
                                        .overlay {
                                            Image(systemName: "music.note")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                }
                            }
                            .frame(width: 46, height: 46)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.title)
                                        .font(.body.weight(isCurrent ? .semibold : .regular))
                                        .foregroundStyle(isCurrent ? Color.blue : Color.primary)
                                        .lineLimit(1)
                                    if queueItem.isRecommended {
                                        Text("Rec")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.blue)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.blue.opacity(0.18), in: Capsule())
                                    }
                                }
                                Text(item.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            if isCurrent {
                                Image(systemName: "waveform")
                                    .foregroundStyle(.blue)
                            } else if item.durationSeconds > 0 {
                                Text(formatDuration(item.durationSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard !editMode.isEditing else { return }
                            onSelectTrack(index)
                        }
                        .id(queueItem.id)
                        .listRowBackground(
                            isCurrent
                                ? Color.blue.opacity(0.14)
                                : Color(red: 0.08, green: 0.08, blue: 0.10)
                        )
                    }
                    .onDelete { offsets in
                        player.removeFromQueue(at: offsets)
                    }
                    .onMove { source, destination in
                        player.moveQueueItems(from: source, to: destination)
                    }
                }
                .listStyle(.plain)
                .environment(\.editMode, $editMode)
                .scrollContentBackground(.hidden)
                .background(Color(red: 0.05, green: 0.05, blue: 0.07).ignoresSafeArea())
                .onAppear {
                    if let activeIndex, items.indices.contains(activeIndex) {
                        proxy.scrollTo(items[activeIndex].id, anchor: .center)
                    }
                }
            }
            .navigationTitle("Up Next")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(editMode.isEditing ? "Done" : "Edit") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            editMode = editMode.isEditing ? .inactive : .active
                        }
                    }
                    .fontWeight(editMode.isEditing ? .semibold : .regular)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if items.count > 1 {
                            Button {
                                player.rollRandomTrack()
                            } label: {
                                Image(systemName: "dice.fill")
                                    .foregroundStyle(.orange)
                            }
                            .accessibilityLabel("Jump to random song")
                        }
                        Button("Close") { dismiss() }
                    }
                }
            }
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Interactive Radio Tuner & Shuffle Mode sheet exposing YouTube Music's `subHeaderChipCloud`
/// modes (*All*, *Familiar*, *Popular*, *Discover*, *Deep cuts*, etc.), quick stations
/// (*Top 100 Indonesia*, *Top 100 Global*, *My Supermix*), and *Roulette (Random Every Next)*.
private struct RadioTunerSheet: View {
    @Environment(AudioPlayerManager.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Shuffle Mode") {
                    ForEach(ShuffleMode.allCases, id: \.self) { mode in
                        Button {
                            player.setShuffleMode(mode)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: icon(for: mode))
                                    .foregroundStyle(color(for: mode))
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.displayName)
                                        .foregroundStyle(.primary)
                                    Text(description(for: mode))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if player.shuffleMode == mode {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.blue)
                                        .fontWeight(.semibold)
                                }
                            }
                        }
                    }

                    if player.queue.count > 1 {
                        Button {
                            player.rollRandomTrack()
                            dismiss()
                        } label: {
                            Label("Roll Surprise Track Now", systemImage: "dice.fill")
                                .foregroundStyle(.orange)
                                .fontWeight(.semibold)
                        }
                    }
                }

                if !player.radioChips.isEmpty {
                    Section("Tune Current Radio") {
                        ForEach(player.radioChips) { chip in
                            Button {
                                player.applyRadioChip(chip)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(chip.title)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if player.activeRadioChipTitle == chip.title || (player.activeRadioChipTitle == nil && chip.isSelected) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("Stations & Discovery") {
                    Button {
                        player.enableSmartShuffle()
                        dismiss()
                    } label: {
                        Label(
                            player.isSmartShuffle ? "Turn Off Smart Interleave" : "Smart Interleave (Mix Recommendations)",
                            systemImage: "sparkles"
                        )
                        .foregroundStyle(player.isSmartShuffle ? .red : .blue)
                    }

                    Button {
                        player.startSupermixRadio()
                        dismiss()
                    } label: {
                        Label("My Supermix (Personalized)", systemImage: "wand.and.stars")
                    }

                    Button {
                        player.startChartsRadio(countryCode: "ID", label: "Top 100 ID", shuffle: true)
                        dismiss()
                    } label: {
                        Label("Top 100 Indonesia (Roulette)", systemImage: "chart.line.uptrend.xyaxis")
                    }

                    Button {
                        player.startChartsRadio(countryCode: "ZZ", label: "Top 100 Global", shuffle: true)
                        dismiss()
                    } label: {
                        Label("Top 100 Global (Roulette)", systemImage: "globe")
                    }
                }
            }
            .navigationTitle("Radio & Shuffle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func icon(for mode: ShuffleMode) -> String {
        switch mode {
        case .off: return "arrow.right"
        case .smartSpread: return "shuffle"
        case .roulette: return "dice.fill"
        }
    }

    private func color(for mode: ShuffleMode) -> Color {
        switch mode {
        case .off: return .secondary
        case .smartSpread: return .blue
        case .roulette: return .orange
        }
    }

    private func description(for mode: ShuffleMode) -> String {
        switch mode {
        case .off: return "Play songs in order."
        case .smartSpread: return "Shuffles once, spreading artists apart evenly."
        case .roulette: return "Picks a random unplayed song on every Next."
        }
    }
}
