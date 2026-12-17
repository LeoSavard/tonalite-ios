# The contract's examples

What the phone and the server send each other, as files both sides' tests read (docs/PEER.md, "The rule").

- `phone/`: written by the phone's tests from its code (`Packages/TonaliteKit/Tests/ServerTests/ContractTests.swift`;
  `TONALITE_CONTRACT_WRITE=1` writes them again after a change that is meant). The server's tests read them.
  - `timeline-everything.json`: a timeline with every field the phone writes, in the server's terms.
- `server/`: the server's own examples, copied from its repository by `dev/peer --contract`, with the commit they
  came from in `SOURCE`. The phone's tests read them. Never edited here.
