import Foundation

/// Where a song stands with looping. Each state means one thing only:
/// - a song without a saved loop is not "unloopable";
/// - "no suitable loop" means the detector ran (current algorithm) and found no candidate that passed
///   its quality checks — it is not proof the song can never be looped (a manual loop can still be made);
/// - "excluded" is the user's own choice ("Never Loop This Song"); saved loops are kept;
/// - "loop features disabled" is the global switch; nothing is deleted.
public enum LoopAvailability: String, CaseIterable, Codable, Sendable {
    case notAnalyzed, candidates, savedLoops, noSuitableLoop, excluded, featuresDisabled

    public var label: String {
        switch self {
        case .notAnalyzed: return "Not Analyzed"
        case .candidates: return "Loop Candidates Available"
        case .savedLoops: return "Has Saved Loops"
        case .noSuitableLoop: return "No Suitable Loop Found"
        case .excluded: return "Excluded by You"
        case .featuresDisabled: return "Loop Features Disabled"
        }
    }

    public var explanation: String {
        switch self {
        case .notAnalyzed: return "Seemless has not looked for loops in this song yet (or the last result is from an older detector)."
        case .candidates: return "The detector found loop points that passed its quality checks."
        case .savedLoops: return "You have saved at least one loop for this song."
        case .noSuitableLoop: return "The detector found no loop point that passed its quality checks. You can still set a loop by hand."
        case .excluded: return "You chose “Never Loop This Song”: it always plays to its end. Saved loops are kept."
        case .featuresDisabled: return "Loop features are turned off in Settings. Saved loops are kept."
        }
    }

    public var symbol: String {
        switch self {
        case .notAnalyzed: return "questionmark.circle"; case .candidates: return "wand.and.stars"; case .savedLoops: return "infinity"
        case .noSuitableLoop: return "minus.circle"; case .excluded: return "arrow.right.to.line"; case .featuresDisabled: return "pause.circle"
        }
    }

    /// The global switch wins, then the user's exclusion, then saved loops, then the detector's result.
    public static func of(featuresEnabled: Bool, excluded: Bool, savedLoops: Int, analysis: AnalysisRecord?) -> LoopAvailability {
        if !featuresEnabled { return .featuresDisabled }
        if excluded { return .excluded }
        if savedLoops > 0 { return .savedLoops }
        guard let a = analysis, a.isCurrent else { return .notAnalyzed }
        return a.result.outcome == .found && !a.result.candidates.isEmpty ? .candidates : .noSuitableLoop
    }
}
