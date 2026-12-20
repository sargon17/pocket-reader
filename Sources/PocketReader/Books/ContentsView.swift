import ReaderCore
import SwiftUI

/// The chapters, and how much and how fast was read.
struct ContentsView: View {
    let reader: Reader
    let library: Library
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if reader.chapters.isEmpty {
                Text("No chapters in this text.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    List {
                        ForEach(reader.chapters.indices, id: \.self) { row($0) }
                    }
                    .listStyle(.plain)
                    .onAppear { if let chapter = reader.chapter, chapter > 4 { scroll.scrollTo(chapter, anchor: .center) } }
                }
            }
        }
        .frame(width: 360, height: reader.chapters.isEmpty ? 200 : 460)
    }

    private var header: some View {
        HStack(spacing: 14) {
            CoverView(item: reader.item, file: library.cover(reader.item.id), side: 72)
                .frame(height: 72).fixedSize(horizontal: true, vertical: false)
            HStack(alignment: .top) {
                let reading = library.item(reader.item.id)?.reading, length = reader.pages.length
                number("\(reader.pages.number(at: reader.atEnd ? reader.book.length : reader.word.offset))", "of \(reader.pages.count) pages")
                number((Double(reading?.today ?? 0) / length).formatted(.number.precision(.fractionLength(0))), "read today")
                number(reading?.pace.map { ($0 / length).formatted(.number.precision(.fractionLength(0))) } ?? "–", "pages an hour")
            }
        }
        .padding(14)
    }

    private func number(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func row(_ index: Int) -> some View {
        let chapter = reader.chapters[index], isCurrent = index == reader.chapter
        return Button { reader.jump(to: chapter.start); done() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(chapter.title).fontWeight(isCurrent ? .semibold : .regular).padding(.leading, chapter.level > 0 ? 16 : 0)
                Spacer(minLength: 0)
                if isCurrent { Image(systemName: "bookmark.fill").font(.caption).accessibilityHidden(true) }
                Text("\(reader.pages.number(at: chapter.start))").monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(index)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

extension Double {
    /// "2 h 10 min", "4 min", "less than 1 min".
    var readingTime: String {
        let minutes = Int((self / 60).rounded())
        return minutes < 1 ? "less than 1 min" : minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
