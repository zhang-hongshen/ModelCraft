//
//  RegularContentView.swift
//  ModelCraft
//
//  Created by Hongshen on 15/5/26.
//

import ModelCraftKit
import SwiftUI
import SwiftData

struct RegularContentView: View {
    
    @Environment(GlobalStore.self) private var store
    
    var body: some View {
        NavigationSplitView {
            AppNavigationView().navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 210)
        } detail: {
            AppDetailView(tab: store.currentTab)
        }
    }
    
}


#if DEBUG
#Preview(traits: .preview) {
    RegularContentView()
}
#endif

