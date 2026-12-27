import os

/// `log stream --predicate 'subsystem == "dev.hop.Hop"'` shows what Hop is doing.
let log = Logger(subsystem: "dev.hop.Hop", category: "hop")
