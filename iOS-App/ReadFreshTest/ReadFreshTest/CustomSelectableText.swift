//
//  CustomSelectableText.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2026/3/19.
//

import SwiftUI

class AutoSizingTextView: UITextView {
    var searchHit: ReadingSearchHit? {
        didSet {
            guard searchHit != oldValue else { return }
            scrolledHit = nil
            setNeedsLayout()
        }
    }

    private var scrolledHit: ReadingSearchHit?
    private var searchScrollScheduled = false

    // 覆寫「內部內容大小」的計算方式
    override var intrinsicContentSize: CGSize {
        // 給定目前的寬度，計算出可以完整容納所有文字的「真實高度」
        let size = sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        return CGSize(width: UIView.noIntrinsicMetric, height: size.height)
    }
    
    // 每次畫面排版更新時，強制重新計算高度
    override func layoutSubviews() {
        super.layoutSubviews()
        invalidateIntrinsicContentSize()
        scheduleSearchScroll()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, searchHit != nil { setNeedsLayout() }
    }

    private func scheduleSearchScroll() {
        guard let searchHit, searchHit != scrolledHit, !searchScrollScheduled else { return }
        searchScrollScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            searchScrollScheduled = false
            guard self.searchHit == searchHit else {
                setNeedsLayout()
                return
            }
            scrollToSearchHit(searchHit)
        }
    }

    private func scrollToSearchHit(_ hit: ReadingSearchHit) {
        let range = hit.match.range
        guard window != nil, bounds.width > 0, let text,
              let original = Range(range, in: text), text[original] == hit.match.originalText,
              let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end) else { return }

        var ancestor = superview
        while ancestor != nil, !(ancestor is UIScrollView) { ancestor = ancestor?.superview }
        guard let scrollView = ancestor as? UIScrollView, scrollView.bounds.height > 0,
              scrollView.contentSize.height > 0 else { return }

        let line = firstRect(for: textRange)
        guard !line.isNull, !line.isEmpty, line.minY.isFinite else { return }

        let point = convert(CGPoint(x: line.midX, y: line.midY), to: scrollView)
        let insets = scrollView.adjustedContentInset
        let top = -insets.top
        let bottom = max(top, scrollView.contentSize.height - scrollView.bounds.height + insets.bottom)
        let offset = point.y - scrollView.bounds.height * 0.45
        scrolledHit = hit
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: min(max(offset, top), bottom)), animated: false)
    }
}


// 建立一個包裝 UIKit UITextView 的 SwiftUI 元件
struct SelectableText: UIViewRepresentable {
    var text: String
    // 接收 SwiftUI 設定的變數
    var fontSize: Double
    var lineSpacing: Double
    var isSelectable = true
    var onAddNote: ((String) -> Void)? = nil
    struct HighlightMark {
        let range: NSRange
        let colorValue: String?
    }

    enum HighlightAction {
        case applyDefaultColor
        case chooseColor
    }

    var highlightMarks: [HighlightMark] = []
    var searchMatches: [ReadingSearchLocation.Match] = []
    var searchHit: ReadingSearchHit?
    var defaultHighlightColor: ReadingAnnotationColor?
    var onHighlight: (([NSRange], HighlightAction) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
    
    func makeUIView(context: Context) -> AutoSizingTextView {
        let textView = AutoSizingTextView()
        // 禁止編輯（讓它看起來像純文字而不是輸入框）
        textView.isEditable = false
        // 關閉滾動，讓它可以適應 SwiftUI 的排版
        textView.isScrollEnabled = false
        // 移除預設的背景色和內邊距
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        // 設定預設字體大小
        textView.font = UIFont.preferredFont(forTextStyle: .body)
        // 這告訴系統：當文字長度遇到螢幕邊緣時，請「妥協換行」，而不是硬撐著往右邊突破。
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        
        return textView
    }
    
    func updateUIView(_ uiView: AutoSizingTextView, context: Context) {
        if uiView.isSelectable != isSelectable {
            uiView.isSelectable = isSelectable
        }
        context.coordinator.onAddNote = onAddNote
        context.coordinator.onHighlight = onHighlight
        context.coordinator.defaultHighlightColor = defaultHighlightColor
        context.coordinator.highlightMarks = highlightMarks
        uiView.delegate = isSelectable && (onAddNote != nil || onHighlight != nil) ? context.coordinator : nil

        // 先準備好新的段落樣式與屬性
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = CGFloat(lineSpacing)
        
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: CGFloat(fontSize)),
            .foregroundColor: UIColor.label,
            .paragraphStyle: paragraphStyle
        ]
        
        // 產出新的富文本
        let newAttributedText = NSMutableAttributedString(string: text, attributes: attributes)
        for mark in highlightMarks where Range(mark.range, in: text) != nil {
            let background = ReadingAnnotationColor.highlightBackground(mark.colorValue, dark: colorScheme == .dark)
            newAttributedText.addAttribute(.backgroundColor, value: background, range: mark.range)
        }
        
        let focusedMatch = searchHit?.match
        let orderedMatches = searchMatches.filter { $0 != focusedMatch } + (focusedMatch.map { [$0] } ?? [])
        for match in orderedMatches {
            guard let range = Range(match.range, in: text), text[range] == match.originalText else { continue }
            let isFocused = focusedMatch == match
            let dark = colorScheme == .dark
            let background: UIColor
            if isFocused {
                background = UIColor(red: 1, green: 0.64, blue: 0.20, alpha: 1)
            } else {
                background = dark ? UIColor(red: 0.43, green: 0.29, blue: 0.06, alpha: 1)
                                  : UIColor(red: 1, green: 0.92, blue: 0.55, alpha: 1)
            }
            newAttributedText.addAttributes([
                .backgroundColor: background,
                .foregroundColor: dark && !isFocused ? UIColor.white : UIColor.black,
                .font: UIFont.boldSystemFont(ofSize: CGFloat(fontSize)),
                .underlineStyle: isFocused ? NSUnderlineStyle.single.rawValue : 0
            ], range: match.range)
        }

        // 【關鍵判斷】比對「目前的富文本」和「新的富文本」是否完全一致
        // 這樣不管是文字改變、字體改變、還是行距改變，只要有不同就會觸發更新
        if uiView.attributedText != newAttributedText {
            uiView.attributedText = newAttributedText
            // 通知系統重新計算高度
            uiView.invalidateIntrinsicContentSize()
        }
        uiView.searchHit = searchHit
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var highlightMarks: [HighlightMark] = []
        var onAddNote: ((String) -> Void)?
        var onHighlight: (([NSRange], HighlightAction) -> Void)?
        var defaultHighlightColor: ReadingAnnotationColor?

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            annotationMenu(for: textView, ranges: [range], suggestedActions: suggestedActions)
        }

        @available(iOS 26.0, *)
        func textView(_ textView: UITextView, editMenuForTextInRanges ranges: [NSValue],
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            annotationMenu(for: textView, ranges: ranges.map(\.rangeValue), suggestedActions: suggestedActions)
        }

        private func annotationMenu(for textView: UITextView, ranges: [NSRange],
                                    suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let text = textView.text else { return nil }
            let selectedRanges = ranges.filter { $0.length > 0 && Range($0, in: text) != nil }
            let excerpt = selectedRanges.map { (text as NSString).substring(with: $0) }.joined(separator: "\n")
            guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

            var actions: [UIMenuElement] = []
            if let onAddNote {
                actions.append(UIAction(title: "加入筆記", image: UIImage(systemName: "note.text")) { _ in
                    textView.resignFirstResponder()
                    onAddNote(excerpt)
                })
            }
            if let onHighlight {
                let overlapsHighlight = highlightMarks.contains { mark in
                    selectedRanges.contains { NSIntersectionRange(mark.range, $0).length > 0 }
                }
                if !overlapsHighlight {
                    let color = defaultHighlightColor
                    let title = color.map { "畫重點 · \($0.title)" } ?? "畫重點"
                    let image = color?.menuSwatch(dark: textView.traitCollection.userInterfaceStyle == .dark)
                        ?? UIImage(systemName: "highlighter")
                    actions.append(UIAction(title: title, image: image) { _ in
                        textView.resignFirstResponder()
                        onHighlight(selectedRanges, .applyDefaultColor)
                    })
                }
                let title = overlapsHighlight ? "編輯重點" : "選擇重點顏色"
                actions.append(UIAction(title: title, image: UIImage(systemName: "paintpalette")) { _ in
                    textView.resignFirstResponder()
                    onHighlight(selectedRanges, .chooseColor)
                })
            }
            guard !actions.isEmpty else { return nil }
            return UIMenu(children: insertingAfterCopy(actions, in: suggestedActions) ?? (actions + suggestedActions))
        }

        private func insertingAfterCopy(_ actions: [UIMenuElement], in elements: [UIMenuElement]) -> [UIMenuElement]? {
            for (index, element) in elements.enumerated() {
                if let command = element as? UICommand,
                   command.action == #selector(UIResponderStandardEditActions.copy(_:)) {
                    var result = elements
                    result.insert(contentsOf: actions, at: index + 1)
                    return result
                }
                if let menu = element as? UIMenu, menu.options.contains(.displayInline),
                   let children = insertingAfterCopy(actions, in: menu.children) {
                    var result = elements
                    result[index] = menu.replacingChildren(children)
                    return result
                }
            }
            return nil
        }
    }
}
