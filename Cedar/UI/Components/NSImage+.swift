//
//  NSImage+.swift
//  Cedar
//
//  Created by Hongshen on 24/3/24.
//

import CedarKit
import AppKit

extension NSImage {

    var aspectRatio: CGFloat {
        size.width / size.height
    }
}
