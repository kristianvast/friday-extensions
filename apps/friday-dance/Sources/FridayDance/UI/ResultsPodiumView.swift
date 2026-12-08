import FridayDanceCore
import SwiftUI

public struct ResultsPodiumView: View {
    @ObservedObject public var controller: DanceGameController

    public var body: some View {
        let ranked = controller.playerScores.sorted { $0.score > $1.score }
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.02, blue: 0.18),
                    Color(red: 0.18, green: 0.04, blue: 0.34),
                    Color(red: 0.04, green: 0.02, blue: 0.12),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 24) {
                VStack(spacing: 6) {
                    Text("PERFORMANCE COMPLETE")
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .tracking(3)
                        .foregroundStyle(.cyan)
                    Text(controller.selectedSong?.song.title ?? "Friday Dance")
                        .font(.system(size: 38, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                    if let winner = ranked.first {
                        Text("👑 \(winner.name) wins with \(winner.score) pts — \(winner.starRank.title)!")
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .foregroundStyle(.yellow)
                    }
                }

                HStack(alignment: .bottom, spacing: 18) {
                    ForEach(Array(ranked.enumerated()), id: \.element.id) { place, player in
                        podiumCard(player: player, place: place + 1)
                    }
                }
                .padding(.horizontal, 28)

                HStack(spacing: 16) {
                    Button("Dance Again") {
                        controller.startSong()
                    }
                    .buttonStyle(NeonPillButtonStyle(color: Color(red: 1.0, green: 0.16, blue: 0.58)))

                    Button("Song Select") {
                        controller.stopToSongSelect()
                    }
                    .buttonStyle(NeonPillButtonStyle(color: .cyan))
                }
            }
            .padding(32)
        }
    }

    private func podiumCard(player: PlayerScoreState, place: Int) -> some View {
        let style = DancerStyle.player(player.id)
        let rank = player.starRank
        return VStack(spacing: 12) {
            if place == 1 {
                Text("👑 #1 WINNER")
                    .font(.system(size: 12, weight: .black, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Color.yellow, in: Capsule())
            } else {
                Text("#\(place)")
                    .font(.system(size: 14, weight: .black, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
            }

            Text(player.name)
                .font(.system(size: 20, weight: .black, design: .rounded))
                .foregroundStyle(.white)

            Text("\(player.score)")
                .font(.system(size: 40, weight: .black, design: .rounded))
                .foregroundStyle(style.neonColor)
                .monospacedDigit()

            HStack(spacing: 5) {
                ForEach(0..<5, id: \.self) { idx in
                    Image(systemName: idx < rank.stars ? "star.fill" : "star")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(idx < rank.stars ? Color.yellow : Color.white.opacity(0.25))
                }
            }

            Text(rank.title)
                .font(.system(size: 13, weight: .black, design: .rounded))
                .tracking(1.5)
                .foregroundStyle(rank.isMegastar ? .cyan : (rank.isSuperstar ? .yellow : .white.opacity(0.8)))

            Divider().background(Color.white.opacity(0.2))

            VStack(spacing: 6) {
                statRow("YEAH! (Gold)", value: player.yeahCount, color: .yellow)
                statRow("PERFECT", value: player.perfectCount, color: Color(red: 0.2, green: 1.0, blue: 0.62))
                statRow("SUPER", value: player.superCount, color: .cyan)
                statRow("GOOD", value: player.goodCount, color: .purple)
                statRow("OK", value: player.okCount, color: .orange)
                statRow("MISS", value: player.missCount, color: Color(red: 1.0, green: 0.3, blue: 0.35))
                statRow("Max Combo", value: player.maxCombo, color: .white)
                statRow("Accuracy", valueText: "\(player.accuracyPercent)%", color: style.neonColor)
            }
        }
        .padding(20)
        .frame(width: 245)
        .background(Color.black.opacity(0.50), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(place == 1 ? Color.yellow : style.neonColor.opacity(0.75), lineWidth: place == 1 ? 3 : 2)
        )
        .shadow(color: (place == 1 ? Color.yellow : style.neonColor).opacity(0.3), radius: 16)
    }

    private func statRow(_ label: String, value: Int? = nil, valueText: String? = nil, color: Color) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.75))
            Spacer()
            Text(valueText ?? "\(value ?? 0)")
                .font(.system(size: 13, weight: .black, design: .monospaced))
                .foregroundStyle(color)
        }
    }
}
