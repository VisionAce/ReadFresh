//
//  CustomSelectableText.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2026/3/19.
//

import SwiftUI

class AutoSizingTextView: UITextView {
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
    var highlightRanges: [NSRange] = []
    var onToggleHighlight: (([NSRange]) -> Void)? = nil

    private static let highlightColor = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.42, green: 0.29, blue: 0.05, alpha: 1)
        }
        return UIColor(red: 1, green: 0.87, blue: 0.46, alpha: 1)
    }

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
        context.coordinator.highlightRanges = highlightRanges
        context.coordinator.onToggleHighlight = onToggleHighlight
        uiView.delegate = isSelectable && (onAddNote != nil || onToggleHighlight != nil) ? context.coordinator : nil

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
        for range in highlightRanges where Range(range, in: text) != nil {
            newAttributedText.addAttribute(.backgroundColor, value: Self.highlightColor, range: range)
        }
        
        // 【關鍵判斷】比對「目前的富文本」和「新的富文本」是否完全一致
        // 這樣不管是文字改變、字體改變、還是行距改變，只要有不同就會觸發更新
        if uiView.attributedText != newAttributedText {
            uiView.attributedText = newAttributedText
            // 通知系統重新計算高度
            uiView.invalidateIntrinsicContentSize()
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onAddNote: ((String) -> Void)?
        var highlightRanges: [NSRange] = []
        var onToggleHighlight: (([NSRange]) -> Void)?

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
            if let onToggleHighlight {
                let overlapsHighlight = selectedRanges.contains { selection in
                    highlightRanges.contains { NSIntersectionRange(selection, $0).length > 0 }
                }
                let title = overlapsHighlight ? "取消畫重點" : "畫重點"
                actions.append(UIAction(title: title, image: UIImage(systemName: "highlighter")) { _ in
                    textView.resignFirstResponder()
                    onToggleHighlight(selectedRanges)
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
