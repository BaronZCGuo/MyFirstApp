//
//  AudioPlayer.swift
//  MyFirstApp
//
//  Created by Baron Guo on 2026/10/23.
//
import AVFoundation
import Combine
import Foundation
import SwiftUI

struct MusicTrack: Identifiable, Hashable {
    let id = UUID()
    let url: URL

    var title: String {
        url.deletingPathExtension().lastPathComponent
    }
}

enum PlayMode {
    case sequence
    case repeatOne
    case shuffle
}

@MainActor
final class MusicLibrary: NSObject, ObservableObject {
    @Published var tracks: [MusicTrack] = []
    @Published var currentTrack: MusicTrack?
    @Published var isPlaying = false
    @Published var sleepMinutes: Int = 0
    @Published var currentTime: TimeInterval = 0
    @Published var totalTime: TimeInterval = 0
    @Published var volume: Float = 1.0
    @Published var playMode: PlayMode = .sequence
    @Published var remainingSleepSeconds: Int = 0

    private(set) var player: AVAudioPlayer?
    private let fileManager = FileManager.default
    private var sleepTimer: Timer?
    private var progressTimer: Timer?

    override init() {
        currentTrack = nil
        super.init()
        refresh()
    }

    func refresh() {
        let rootDocumentsURL = documentsRootURL
        let musicFolder = musicFolderURL

        if !fileManager.fileExists(atPath: musicFolder.path) {
            do {
                try fileManager.createDirectory(at: musicFolder, withIntermediateDirectories: true)
            } catch {
                print("创建 Music 文件夹失败：\(error.localizedDescription)")
            }
        }

        let candidateFolders = [rootDocumentsURL, musicFolder]
        var allTracks: [MusicTrack] = []
        var seenURLs: Set<String> = []

        for folder in candidateFolders {
            guard fileManager.fileExists(atPath: folder.path) else { continue }

            let allowedExtensions: Set = ["mp3", "m4a", "wav", "aac", "aiff", "caf", "flac", "alac"]
            let enumerator = fileManager.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])

            let folderTracks: [MusicTrack] = enumerator?
                .compactMap { $0 as? URL }
                .filter { allowedExtensions.contains($0.pathExtension.lowercased()) }
                .filter { !seenURLs.contains($0.path) }
                .map { url in
                    seenURLs.insert(url.path)
                    return MusicTrack(url: url)
                } ?? []

            allTracks.append(contentsOf: folderTracks)
        }

        tracks = allTracks.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }

        if currentTrack == nil, let first = tracks.first {
            currentTrack = first
        }
    }

    func play(_ track: MusicTrack) {
        if let player, player.isPlaying {
            player.delegate = nil
            player.stop()
        }

        prepareAudioSession()

        do {
            let player = try AVAudioPlayer(contentsOf: track.url)
            self.player = player
            player.delegate = self
            player.volume = volume
            player.prepareToPlay()
            player.play()
            currentTrack = track
            isPlaying = true
            currentTime = 0
            totalTime = player.duration
            startProgressTimer()
        } catch {
            print("播放失败：\(error.localizedDescription)")
            isPlaying = false
        }
    }

    func togglePlayPause() {
        guard let player else { return }

        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopProgressTimer()
        } else if let currentTrack {
            prepareAudioSession()
            player.play()
            isPlaying = true
            startProgressTimer()
            currentTime = player.currentTime
        }
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let clampedTime = max(0, min(time, player.duration))
        player.currentTime = clampedTime
        currentTime = clampedTime
    }

    func playPreviousTrack() {
        guard let currentTrack, !tracks.isEmpty else { return }

        if playMode == .repeatOne {
            play(currentTrack)
            return
        }

        let currentIndex = tracks.firstIndex(where: { $0.url == currentTrack.url }) ?? 0
        let previousIndex = currentIndex == 0 ? tracks.count - 1 : currentIndex - 1
        play(tracks[previousIndex])
    }

    func playNextTrack() {
        guard let currentTrack, !tracks.isEmpty else { return }

        switch playMode {
        case .repeatOne:
            play(currentTrack)
        case .shuffle:
            let availableTracks = tracks.filter { $0.url != currentTrack.url }
            let nextTrack = availableTracks.randomElement() ?? currentTrack
            play(nextTrack)
        case .sequence:
            let currentIndex = tracks.firstIndex(where: { $0.url == currentTrack.url }) ?? 0
            let nextIndex = (currentIndex + 1) % tracks.count
            play(tracks[nextIndex])
        }
    }

    func stop() {
        player?.delegate = nil
        player?.stop()
        isPlaying = false
        cancelSleepTimer()
        stopProgressTimer()
    }

    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        sleepMinutes = minutes
        remainingSleepSeconds = minutes * 60

        guard minutes > 0 else { return }

        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.remainingSleepSeconds -= 1

            if self.remainingSleepSeconds <= 0 {
                self.stop()
                self.sleepMinutes = 0
                self.remainingSleepSeconds = 0
                self.cancelSleepTimer()
            }
        }
    }

    private func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
    }

    private func prepareAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            print("设置音频会话失败：\(error.localizedDescription)")
        }
    }

    private func startProgressTimer() {
        stopProgressTimer()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let player = self.player else { return }
            self.currentTime = player.currentTime
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    var documentsRootURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var musicFolderURL: URL {
        documentsRootURL.appendingPathComponent("Music", isDirectory: true)
    }
}

extension MusicLibrary: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.isPlaying else { return }

            self.currentTime = 0
            self.isPlaying = false
            self.stopProgressTimer()

            guard let currentTrack, !self.tracks.isEmpty else { return }
            let currentIndex = self.tracks.firstIndex(where: { $0.url == currentTrack.url }) ?? 0
            let nextIndex = (currentIndex + 1) % self.tracks.count
            self.play(self.tracks[nextIndex])
        }
    }
}

struct AudioPlayerContentView: View {
    @StateObject private var library = MusicLibrary()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("音乐列表")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Spacer()
                    Button("刷新") {
                        library.refresh()
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)

                VStack(spacing: 8) {
                    HStack {
                        Text("定时关闭")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            Button("关闭") { library.setSleepTimer(minutes: 0) }
                            Button("5 分钟") { library.setSleepTimer(minutes: 5) }
                            Button("15 分钟") { library.setSleepTimer(minutes: 15) }
                            Button("30 分钟") { library.setSleepTimer(minutes: 30) }
                            Button("60 分钟") { library.setSleepTimer(minutes: 60) }
                        } label: {
                            Text(library.sleepMinutes > 0 ? "\(formatCountdown(library.remainingSleepSeconds))" : "未设置")
                                .font(.subheadline)
                                .foregroundStyle(.blue)
                        }
                    }
                    .padding(.horizontal)

                    HStack {
                        Text("播放模式")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            Button("顺序播放") { library.playMode = .sequence }
                            Button("单曲循环") { library.playMode = .repeatOne }
                            Button("随机播放") { library.playMode = .shuffle }
                        } label: {
                            Text(modeLabel(for: library.playMode))
                                .font(.subheadline)
                                .foregroundStyle(.blue)
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.top, 4)
                .background(.regularMaterial)

                List {
                    if let currentTrack = library.currentTrack {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(currentTrack.title)
                                    .font(.headline)
                            }
                        }
                    }

                    if library.tracks.isEmpty {
                        Section {
                            Text("没有发现音乐文件")
                                .foregroundStyle(.secondary)
                            Text("把 mp3 放到 App 的 Documents 根目录，或 Documents/Music。然后点右上角\"刷新\"。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(library.tracks) { track in
                            Button {
                                library.play(track)
                            } label: {
                                HStack {
                                    Image(systemName: library.currentTrack?.url == track.url && library.isPlaying ? "pause.fill" : "play.fill")
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(track.title)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(track.url.pathExtension.uppercased())
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let currentTrack = library.currentTrack {
                    VStack(alignment: .leading, spacing: 6) {
                        Divider()

                        Slider(value: Binding(
                            get: { library.currentTime },
                            set: { newValue in library.seek(to: newValue) }
                        ), in: 0...max(library.totalTime, 1))

                        HStack {
                            Text(formatTime(library.currentTime))
                            Spacer()
                            Text(formatTime(library.totalTime))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(currentTrack.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Text(library.isPlaying ? "正在播放" : "已暂停")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            HStack(spacing: 18) {
                                Button {
                                    library.playPreviousTrack()
                                } label: {
                                    Image(systemName: "backward.fill")
                                        .font(.title3)
                                }

                                Button {
                                    library.togglePlayPause()
                                } label: {
                                    Image(systemName: library.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.title2)
                                }

                                Button {
                                    library.playNextTrack()
                                } label: {
                                    Image(systemName: "forward.fill")
                                        .font(.title3)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(.thinMaterial)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                library.refresh()
            }
        }
    }

    private func modeLabel(for mode: PlayMode) -> String {
        switch mode {
        case .sequence:
            return "顺序"
        case .repeatOne:
            return "单曲"
        case .shuffle:
            return "随机"
        }
    }

    private func formatTime(_ value: TimeInterval) -> String {
        let totalSeconds = Int(value)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let remainingSeconds = seconds % 60
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }
}
