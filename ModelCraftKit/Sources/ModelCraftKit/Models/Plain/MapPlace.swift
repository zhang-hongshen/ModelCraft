//
//  MapPlace.swift
//  ModelCraft
//
//  Created by Hongshen on 21/2/26.
//

import Foundation

public struct MapPlace: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let name: String
    public let address: String
    public let latitude: Double
    public let longitude: Double
    public let distanceInMeters: Double?
    public let phoneNumber: String?
    public let website: String?
    
    public init(name: String, address: String, latitude: Double, longitude: Double, distanceInMeters: Double? = nil,
         phoneNumber: String? = nil, website: String? = nil) {
        self.id = UUID()
        self.name = name
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.distanceInMeters = distanceInMeters
        self.phoneNumber = phoneNumber
        self.website = website
    }
    
    public var distance: String? {
        guard let meters = distanceInMeters else { return nil }
        
        let formatter = MeasurementFormatter()
        formatter.unitOptions = .naturalScale
        formatter.numberFormatter.maximumFractionDigits = 1
        
        let measurement = Measurement(value: meters, unit: UnitLength.meters)
        return formatter.string(from: measurement)
    }
    
}
