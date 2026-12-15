let kind = SystemKeychain.self
let store = kind.init(service: name, dataProtection: true, fallback: true, log: log)
let split = SystemKeychain
    .init(service: name, dataProtection: false, fallback: false, log: log)
