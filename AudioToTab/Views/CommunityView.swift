import SwiftUI

struct CommunityView: View {
    @Environment(CommunityModel.self) private var community

    var body: some View {
        List {
            if let error = community.feedError {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Community unavailable", systemImage: "wifi.exclamationmark")
                            .font(.subheadline.weight(.semibold))
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try again") {
                            Task {
                                if community.canLoadMore {
                                    await community.loadMore()
                                } else {
                                    await community.refresh()
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)
                }
            }

            if community.isLoading && community.tabs.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading shared tabs…")
                        .foregroundStyle(.secondary)
                }
            } else if community.tabs.isEmpty && community.feedError == nil {
                Section {
                    ContentUnavailableView(
                        "No shared tabs yet",
                        systemImage: "person.2",
                        description: Text("Finish a tab and choose Share to community from its menu. Only the public sheet and its arrangement details are published.")
                    )
                }
            } else if !community.tabs.isEmpty {
                Section {
                    ForEach(community.tabs) { tab in
                        NavigationLink(value: tab) {
                            CommunityTabRow(tab: tab)
                        }
                    }
                } header: {
                    EmptyView()
                } footer: {
                    Text("Only the public sheet and its arrangement details are shared. Audio and raw note events stay with the person who shared the tab.")
                }

                if community.canLoadMore {
                    Section {
                        Button {
                            Task { await community.loadMore() }
                        } label: {
                            if community.isLoadingMore {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("Loading more…")
                                }
                                .frame(maxWidth: .infinity)
                            } else {
                                Label("Load more", systemImage: "arrow.down.circle")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .disabled(community.isLoadingMore)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Community")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await community.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(community.isLoading || community.isLoadingMore)
                .accessibilityLabel("Refresh community tabs")
            }
        }
        .task {
            await community.loadIfNeeded()
        }
        .refreshable {
            await community.refresh()
        }
        .navigationDestination(for: CommunityTab.self) { tab in
            CommunityTabDetailView(tab: tab)
        }
    }
}

private struct CommunityTabRow: View {
    let tab: CommunityTab

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "music.note.list")
                .font(.headline)
                .foregroundStyle(.tint)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(tab.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)

                Text("by \(tab.author) · \(tab.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(tab.noteSummary)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Text(tab.voiceLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tint)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}
