//
//  AXUIElement+.swift
//  ModelCraft
//
//  Created by Hongshen on 14/6/26.
//

import ApplicationServices

extension AXUIElement {
    
    public var role: String? { getAttribute(kAXRoleAttribute) }
    public var subrole: String? { getAttribute(kAXSubroleAttribute) }
    public var identifier: String? { getAttribute(kAXIdentifierAttribute) }
    public var title: String? { getAttribute(kAXTitleAttribute) }
    public var description: String? { getAttribute(kAXDescriptionAttribute) }
    public var value: Value? {
        switch role ?? kAXUnknownRole {
        case kAXCheckBoxRole, kAXRadioButtonRole:
            (getAttribute(kAXValueAttribute) as Int?).map { .bool($0 == 1) }
        case kAXSliderRole, kAXScrollBarRole, kAXProgressIndicatorRole, kAXLevelIndicatorRole:
            
            (getAttribute(kAXValueAttribute) as Double?).map { .double($0) }
        default:
            (getAttribute(kAXValueAttribute) as String?).map { .string($0) }
        }
    }
    public var help: String? { getAttribute(kAXHelpAttribute) }
    public var focused: Bool? { getAttribute(kAXFocusedAttribute) }
    public var enabled: Bool? {getAttribute(kAXEnabledAttribute) }
    public var position: CGPoint? {
        guard let positionValue: AXValue = getAttribute(kAXPositionAttribute) else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(positionValue, .cgPoint, &point) else {
            return nil
        }
        return point
    }
    public var size: CGSize? {
        guard let sizeValue: AXValue = getAttribute(kAXSizeAttribute) else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }
        return size
    }
    public var frame: CGRect? {
        guard let point: CGPoint = position, let size: CGSize = size else { return nil }
        return CGRect(origin: point, size: size)
    }
    public var children: [AXUIElement] { getAttribute(kAXChildrenAttribute) ?? [] }
    public var parent: AXUIElement? { getAttribute(kAXParentAttribute) }
    public var actions: [String] {
        var actionNames: CFArray?
        let result = AXUIElementCopyActionNames(self, &actionNames)
        guard result == .success, let names = actionNames as? [String] else { return [] }
        return names
    }
    
    public var attributeNames: [String] {
        var attributeNames: CFArray?
        let result = AXUIElementCopyAttributeNames(self, &attributeNames)
        guard result == .success, let names = attributeNames as? [String] else { return [] }
        return names
    }
    
    public func getAttribute<T>(_ attribute: String) -> T? {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(self, attribute as CFString, &value)
        guard result == .success else { return nil }
        return value as? T
    }
    
    public func setAttribute(_ attribute: String, value: CFTypeRef) -> AXError {
        let error = AXUIElementSetAttributeValue(self, attribute as CFString, value)
        return error
    }
    
    @discardableResult
    public func performAction(_ action: String) -> Bool {
        guard actions.contains(action) else {
            print("⚠️ Warning: Element \(self.role) does not support action: \(action)")
            return false
        }
        
        let result = AXUIElementPerformAction(self, action as CFString)
        return result == .success
    }
    
    
    
    
}
 
