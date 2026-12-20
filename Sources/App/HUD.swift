import SwiftUI

/// Compact status line, top-left: run state, tick, population, speed numbers.
struct HUD: View {
    @ObservedObject var controller: SimController

    var body: some View {
        let s = controller.stats
        HStack(spacing: 12) {
            Text(controller.paused ? "⏸ пауза" : controller.turbo ? "⏩ турбо" : "▶ ×\(controller.speed)")
                .fontWeight(.semibold)
            Text("тик \(s.tick)")
            Text("особей \(s.population)")
            Text(String(format: "%.0f тиков/с · %.2f мс/тик · %.0f fps", s.ticksPerSecond, s.msPerTick, s.fps))
                .foregroundStyle(.white.opacity(0.6))
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
        .padding(10)
    }
}
