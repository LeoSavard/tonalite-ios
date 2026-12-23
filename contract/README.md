# The contract's examples

What the phone and the server send each other, as files both sides' tests read (docs/PEER.md, "The rule").

- `phone/`: written by the phone's tests from its code (`Packages/TonaliteKit/Tests/ServerTests/ContractTests.swift`;
  `TONALITE_CONTRACT_WRITE=1` writes them again after a change that is meant). The server's tests read them.
  - `timeline-everything.json`: a timeline with every field the phone writes, in the server's terms.
  - `pipeline.json`: the phone's pipeline constants in the server's shape and key names, only the keys the phone
    implements (`PipelineContractTests.swift`): the process versions, the local-contrast map's, the tone curve's,
    the film's, the masks' and the haze's constants. The server's test `the_phones_pipeline_is_the_servers` holds
    every key of it to its own value (docs/PEER.md, "The rule", 5).
  - `push-plan-panorama.json`, `panorama-merge-way.json` (`PanoramasTests`): the plan asked for a panorama's package,
    and the body that asks the server for a way to merge it (docs/PANORAMA.md, "Sent to your server, and three ways").
- `server/`: the server's own examples, copied from its repository by `dev/peer --contract`, with the commit they
  came from in `SOURCE` (a second line there names examples taken from another of its branches, ahead of the rest).
  The phone's tests read them. Never edited here.
  - `pipeline.json`: the server's constants, written by its worker's `contract` test from the code: `process`
    (the version and the versions each change of rendering took), `ingest` (its caches' generations), `develop`
    (every constant that shapes a pixel, by stage) and `parity` (its ΔE bounds). `PipelineContractTests` holds the
    phone's constants to it by path; the keys the phone doesn't implement are listed in docs/PARITY.md,
    "Constants held to the server".
