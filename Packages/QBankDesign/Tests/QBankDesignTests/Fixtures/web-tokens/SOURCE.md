# Web token fixtures

`colors.css`, `spacing.css` and `typography.css` are copies of the QBank web app's design tokens (`apps/web/src/styles/` in the private web repo, commit `438a1f5`, which added the Slate palette), unmodified apart from one later change carried over by hand: Dusk's guesses took the lavender ramp, and the peach ramp it used is gone. The tests resolve them the way a browser does and check every Swift token against them.

When the web tokens change, copy the new files here and run `swift test`: each failure names the token that drifted.
