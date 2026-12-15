let store = SystemKeychain(service: name, dataProtection: true, fallback: true, log: log)
let made = SystemKeychain.init(service: name, dataProtection: false, fallback: false, log: log)
let typed: SystemKeychain = .init(service: name, dataProtection: true, fallback: false, log: log)
