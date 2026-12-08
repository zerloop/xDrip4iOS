//
//  ICanI6+CoreDataClass.swift
//  xdrip
//

import Foundation
import CoreData

/// iCan i6 passive co-listener peripheral. Session state (last sequence number, active sensor ID)
/// lives in UserDefaults under the "icanI6." prefix; this entity only carries firmware.
public class ICanI6: NSManagedObject {

    init(address: String, name: String, alias: String?, nsManagedObjectContext: NSManagedObjectContext) {

        let entity = NSEntityDescription.entity(forEntityName: "ICanI6", in: nsManagedObjectContext)!

        super.init(entity: entity, insertInto: nsManagedObjectContext)

        blePeripheral = BLEPeripheral(address: address, name: name, alias: alias, bluetoothPeripheralType: .ICanI6Type, nsManagedObjectContext: nsManagedObjectContext)

    }

    private override init(entity: NSEntityDescription, insertInto context: NSManagedObjectContext?) {
        super.init(entity: entity, insertInto: context)
    }

}
