import SwiftUI
import Charts
import PasteCore

struct AnalyticsDashboardView: View {
    @Bindable var appState: AppState
    @State private var selectedDay: DailyCopyStat?
    @State private var selectedHour: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header
                HStack {
                    Text("复制数据看板")
                        .font(.system(size: 18, weight: .semibold))
                    Spacer()
                    Picker("", selection: $appState.analyticsDays) {
                        Text("近 7 天").tag(7)
                        Text("近 30 天").tag(30)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }

                // KPI Cards
                HStack(spacing: 12) {
                    kpiCard(title: "今日复制", value: "\(appState.analytics.todayCount)")
                    kpiCard(title: "近 \(appState.analyticsDays) 天", value: "\(appState.analytics.totalInRange)")
                    kpiCard(
                        title: "高频时段",
                        value: String(format: "%02d:00", appState.analytics.peakHour)
                    )
                    kpiCard(title: "历史记录", value: "\(appState.totalCount)")
                }

                // Charts Grid
                HStack(alignment: .top, spacing: 14) {
                    dailyChartCard
                    hourlyChartCard
                }

                // Top Apps
                topAppsCard
            }
            .padding(20)
        }
        .frame(minWidth: 760, minHeight: 540)
        .onAppear {
            appState.refreshStats()
        }
        .onChange(of: appState.analyticsDays) { _, _ in
            appState.refreshStats()
        }
    }

    private func kpiCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 24, weight: .bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var dailyChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("每日复制数量")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let selectedDay {
                    Text("\(selectedDay.shortLabel)：\(selectedDay.total) 次")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Chart(appState.analytics.dailyStats) { stat in
                BarMark(
                    x: .value("日期", stat.shortLabel),
                    y: .value("次数", stat.total)
                )
                .foregroundStyle(Color.accentColor.gradient)
                .cornerRadius(4)
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 7))
            }
            .frame(height: 190)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var hourlyChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("24 小时时段分布")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(String(format: "峰值 %02d:00（%d 次）", appState.analytics.peakHour, appState.analytics.peakHourCount))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Chart(appState.analytics.hourlyStats) { stat in
                BarMark(
                    x: .value("小时", stat.hour),
                    y: .value("次数", stat.count)
                )
                .foregroundStyle(stat.hour == appState.analytics.peakHour ? Color.green.gradient : Color.indigo.gradient)
                .cornerRadius(3)
            }
            .chartXScale(domain: 0...23)
            .chartXAxis {
                AxisMarks(values: [0, 4, 8, 12, 16, 20, 23]) { value in
                    AxisValueLabel {
                        if let hr = value.as(Int.self) {
                            Text(String(format: "%02d", hr))
                        }
                    }
                }
            }
            .frame(height: 190)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var topAppsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("来源应用")
                .font(.system(size: 13, weight: .semibold))

            if appState.analytics.topApps.isEmpty {
                Text("暂无统计数据")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                let maxAppCount = max(1, appState.analytics.topApps.map(\.count).max() ?? 1)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(appState.analytics.topApps) { app in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(app.appName)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(app.count)")
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            GeometryReader { geo in
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(.primary.opacity(0.08))
                                    .overlay(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(Color.accentColor)
                                            .frame(width: geo.size.width * CGFloat(app.count) / CGFloat(maxAppCount))
                                    }
                            }
                            .frame(height: 6)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
