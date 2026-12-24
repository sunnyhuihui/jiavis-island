import ActivityKit
import WidgetKit
import SwiftUI

@main
struct IslandActivity: Widget {
    private let mint = Color(red:0.33,green:0.93,blue:0.81)
    private func mascot(_ size: CGFloat) -> some View {
        Image("Jarvis01").resizable().scaledToFit().frame(width:size,height:size * 0.68)
    }
    private func counts(_ state: IslandAttributes.ContentState, stale: Bool) -> some View {
        HStack(spacing:12) {
            if stale {
                Label("打开刷新",systemImage:"arrow.clockwise").foregroundStyle(.secondary)
            } else {
                Label("\(state.working) 进行中",systemImage:"waveform").foregroundStyle(mint)
                if state.waiting > 0 {
                    Label("\(state.waiting) 待确认",systemImage:"hand.raised.fill").foregroundStyle(.orange)
                }
            }
        }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for:IslandAttributes.self) { context in
            HStack(spacing:14) {
                mascot(61)
                VStack(alignment:.leading,spacing:6) {
                    Text("Jarvis").font(.headline)
                    counts(context.state,stale:context.isStale)
                }
                Spacer(minLength:0)
                if let since = context.state.since, !context.isStale {
                    Text(since,style:.timer).monospacedDigit().font(.callout).lineLimit(1).frame(width:68)
                }
            }.foregroundStyle(.white).padding(18)
                .activityBackgroundTint(Color(red:0.045,green:0.075,blue:0.105))
                .activitySystemActionForegroundColor(mint)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack { mascot(38); Text("Jarvis").font(.headline) }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let since = context.state.since, !context.isStale {
                        Text(since,style:.timer).font(.headline.monospacedDigit()).frame(width:85).foregroundStyle(mint)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        counts(context.state,stale:context.isStale)
                        Spacer()
                        Image(systemName:"chevron.right").foregroundStyle(.secondary)
                    }.padding(.horizontal,7).padding(.bottom,5)
                }
            } compactLeading: {
                mascot(26)
            } compactTrailing: {
                if context.isStale { Image(systemName:"arrow.clockwise").font(.caption) }
                else {
                    HStack(spacing:3) {
                        Image(systemName:context.state.waiting > 0 ? "hand.raised.fill" : "waveform")
                        Text(String(context.state.waiting > 0 ? context.state.waiting : context.state.working))
                    }.font(.caption.bold()).foregroundStyle(context.state.waiting > 0 ? Color.orange : mint)
                }
            } minimal: {
                if context.isStale { Image(systemName:"arrow.clockwise").font(.caption) }
                else if context.state.waiting > 0 { Image(systemName:"hand.raised.fill").foregroundStyle(.orange) }
                else { mascot(22) }
            }.keylineTint(context.state.waiting > 0 ? .orange : mint)
        }
    }
}
