extension SystemKeychain {
    static func make(log: @escaping @Sendable (String) -> Void) -> Self {
        Self(service: "example", dataProtection: false, fallback: false, log: log)
    }
}
