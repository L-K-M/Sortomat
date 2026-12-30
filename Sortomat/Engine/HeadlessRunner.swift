import Foundation

/// Command-line entry points used by tests, scripts and launchd jobs. Runs the
/// same Pipeline the GUI uses, then exits.
enum HeadlessRunner {
    enum Command: String, CaseIterable {
        case scanOnce = "scan-once"
        case preview
        case undo
        case help
        case version
    }

    /// How a run ended; the raw value is the exit code.
    enum Outcome: Int32 {
        case clean = 0
        case failed = 1
        /// Nothing was tried, on purpose: another process owns the records, or
        /// Sortomat is paused.
        case held = 3
    }

    /// Held for the whole run (a static so ARC can't release it early); the
    /// process exit releases it.
    private static var lock: ProcessLock?

    /// The command an argument names, accepting the usual spellings of the two
    /// informational ones. Unknown words yield nil.
    static func command(for argument: String) -> Command? {
        switch argument {
        case "--help", "-h", "-help": return .help
        case "--version", "-v", "-version": return .version
        default: return Command(rawValue: argument)
        }
    }

    static var usage: String { L10n.t("headless.usage") }

    static func run(_ arguments: [String]) async -> Never {
        guard let first = arguments.first, let command = command(for: first) else {
            FileHandle.standardError.write(Data((L10n.t("headless.unknownCommand", arguments.first ?? "") + "\n\n" + usage + "\n").utf8))
            exit(64)
        }
        switch command {
        case .help:
            print(usage)
            exit(0)
        case .version:
            print(L10n.t("headless.version", AppInfo.shortVersion, AppInfo.buildVersion))
            exit(0)
        case .scanOnce, .preview, .undo:
            break
        }
        // Every remaining subcommand writes the ledger and/or journal. Running
        // beside a live GUI (or a second headless run) clobbers records —
        // refuse politely instead.
        lock = ProcessLock.acquire()
        if lock == nil {
            FileHandle.standardError.write(Data((L10n.t("process.locked") + "\n").utf8))
            exit(Outcome.held.rawValue)
        }
        switch command {
        case .scanOnce:
            await scanOnce(apply: true)
        case .preview:
            await scanOnce(apply: false)
        case .undo:
            undoLast()
        case .help, .version:
            exit(0) // handled above
        }
    }

    private static func scanOnce(apply: Bool) async -> Never {
        let config = ConfigStore.load()
        exit(await pass(config: config, apiKey: Keychain.apiKey() ?? "", apply: apply).rawValue)
    }

    /// One pass over every enabled rule. The pause and the monthly limit hold
    /// it as they hold a pass in the app. Battery and Low Power Mode don't: a
    /// run started by hand should work there too. Apart from `scanOnce` so a
    /// test can call it: that one ends the process.
    static func pass(config: Config, apiKey: String, apply: Bool) async -> Outcome {
        // The pause is an emergency brake, stored in the config so that it
        // outlives the app. Without this check, quitting the paused app was
        // what let a scheduled job run the misfiling rule again. A preview
        // moves nothing and stays available, as it does in the app.
        if apply && config.paused {
            FileHandle.standardError.write(Data((L10n.t("headless.paused") + "\n").utf8))
            return .held
        }
        if config.providerRequiresKey && apiKey.isEmpty {
            // Not fatal anymore: deterministic pre-rules still run without a
            // key; files that need the model are deferred and reported per rule.
            // stderr: stdout is the machine-readable OK/ERR stream a launchd
            // job or a shell pipeline reads.
            FileHandle.standardError.write(Data((L10n.t("error.noKey") + "\n").utf8))
        }

        let pipeline = Pipeline()
        var outcome = Outcome.clean
        var spend = SpendStore.load()
        // One pass is one undoable batch, exactly as in the GUI — without a
        // shared id `Sortomat undo` reversed only the last rule's moves.
        let batchID = UUID()
        for rule in config.rules.inExecutionOrder() {
            // Asked again for every rule: a limit reached by one stops the next.
            let withinBudget = AppState.withinBudget(spend: spend.usage.cost(at: config),
                                                     ceiling: config.monthlyBudget)
            let result = await pipeline.scan(
                rule: rule, config: config, apiKey: apiKey, forcePreview: !apply,
                batchID: batchID, modelAllowed: withinBudget
            )
            // Saved for every rule: a run that is killed has spent it anyway.
            spend.add(result.usage)
            spend.save()
            for entry in result.entries {
                print((entry.ok ? "OK   " : "ERR  ") + entry.message)
                ConfigStore.appendLog(entry.message)
                if !entry.ok { outcome = .failed }
            }
        }
        await pipeline.persist()
        return outcome
    }

    private static func undoLast() -> Never {
        // The whole journal: a pass over a big folder can journal more than a
        // few hundred moves, and a truncated window makes `lastBatch` reverse
        // only part of the batch while still printing success.
        let entries = Journal.recent(limit: .max)
        let batch = Journal.lastBatch(in: entries)
        guard !batch.isEmpty else {
            print(L10n.t("headless.nothingToUndo"))
            exit(0)
        }
        // Pin every restored file as skipped in the ledger — otherwise the
        // next scan-once re-classifies (re-pays for) it and moves it right
        // back. The GUI undo path does the same via AppState.undo.
        let ledger = Ledger()
        var failed = false
        for entry in batch {
            do {
                try Journal.undo(entry)
                if !entry.wasCopy {
                    let fingerprint = Ledger.fingerprint(URL(fileURLWithPath: entry.sourcePath))
                    ledger.record(ruleID: entry.ruleID, fingerprint: fingerprint, status: .skipped)
                }
                print(L10n.t("headless.undone", entry.destinationPath, entry.sourcePath))
            } catch {
                print(L10n.t("headless.undoFailed", entry.destinationPath, error.localizedDescription))
                failed = true
            }
        }
        ledger.save()
        exit(failed ? 1 : 0)
    }
}
