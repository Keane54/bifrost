// The colours of a session wherever it's listed: its state, and its place on the watchlist.
import BifrostLook
import BifrostSessions

extension Tone {
    package var colour: TokenColour {
        switch self {
        case .active: ThemeTokens.textStrong
        case .new: Look.new
        case .red: ThemeTokens.boxRed
        case .dim: ThemeTokens.textDim
        case .parked: ThemeTokens.parked
        }
    }
}

extension WatchColour {
    package var token: TokenColour {
        switch self {
        case .darkRed: ThemeTokens.watchDarkRed
        case .red: ThemeTokens.watchRed
        case .amber: ThemeTokens.watchAmber
        case .yellow: ThemeTokens.watchYellow
        case .green: ThemeTokens.watchGreen
        case .lightBlue: ThemeTokens.watchLightBlue
        case .darkBlue: ThemeTokens.watchDarkBlue
        case .white: ThemeTokens.watchWhite
        }
    }
}
