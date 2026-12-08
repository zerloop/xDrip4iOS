//
//  ICanI6+BluetoothPeripheral.swift
//  xdrip
//

import Foundation

extension ICanI6: BluetoothPeripheral {

    func bluetoothPeripheralType() -> BluetoothPeripheralType {
        return .ICanI6Type
    }

}
