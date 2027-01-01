//
//  CopyButton.swift
//  Cedar
//
//  Created by Hongshen on 13/4/24.
//

import ModelCraftKit
import SwiftUI

struct CopyButton: View {
    
    var style: ButtonStyle = .iconAndText
    var action: () -> Void = {}
    
    @State private var copied = false
    
    var body: some View {
        Button {
            action()
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(3))
                copied = false
            }
        } label: {
            switch style {
            case .iconOnly:
                Image(systemName: copied ? "checkmark" : "square.on.square")
            case .textOnly:
                Text(copied ? "Copied" : "Copy")
            case .iconAndText:
                Label(copied ? "Copied" : "Copy",
                      systemImage: copied ? "checkmark" : "square.on.square")
            }
        }
    }
}

#Preview {
    CopyButton()
    CopyButton(style: .iconOnly)
    CopyButton(style: .textOnly)
}
