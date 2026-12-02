//
//  Errno.swift
//  
//
//  Created by Alsey Coleman Miller on 4/26/22.
//

#if canImport(System) && !canImport(Darwin)
import System
#else
import SystemPackage
#endif

extension Errno {
  internal static var current: Errno {
    get { Errno(rawValue: system_errno) }
    set { system_errno = newValue.rawValue }
  }
}
