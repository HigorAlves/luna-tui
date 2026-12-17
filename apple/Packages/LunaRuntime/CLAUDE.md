# Package LunaRuntime

Local package. Processes and sockets: LineProcess, PTYProcess, LoginShell, ChildEnvironment, UnixSocket, HTTPMessage.

## Files

### LunaRuntime/Process/
- `ChildEnvironment.swift`
- `LineProcess.swift`
- `LoginShell.swift`
- `PTYProcess.swift` — openpty + posix_spawn: the terminal view's CLI

### LunaRuntime/Socket/
- `HTTPMessage.swift`
- `UnixSocket.swift`
