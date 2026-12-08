//
//  ICanI6+CoreDataProperties.swift
//  xdrip
//

import Foundation
import CoreData

extension ICanI6 {

    @nonobjc public class func fetchRequest() -> NSFetchRequest<ICanI6> {
        return NSFetchRequest<ICanI6>(entityName: "ICanI6")
    }

    /// blePeripheral is required to conform to protocol BluetoothPeripheral
    @NSManaged public var blePeripheral: BLEPeripheral

    /// software version from Device Information (0x2A28), if read
    @NSManaged public var firmware: String?

}
