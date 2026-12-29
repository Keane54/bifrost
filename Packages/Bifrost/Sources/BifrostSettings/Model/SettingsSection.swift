// Which part of the code draws a row, and what its rows save under. Where somebody finds a row is
// in SettingsTable, and one page can have rows of several of these.
package enum SettingsSection: Sendable, CaseIterable {
    case general, slash, keys, reviews, dailyUpdate, connections, live, skills, modules, updates
}
