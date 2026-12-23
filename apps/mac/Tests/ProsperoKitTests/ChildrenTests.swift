import Foundation
import Testing
@testable import ProsperoKit

@Test func helperWorkReadsAsText() throws {
  let events = try JSONDecoder().decode([JSON].self, from: Data(#"""
    [{"kind":"assistant.text","msgId":"1","text":"Look"},{"kind":"assistant.text","msgId":"1","text":"ing"},
     {"kind":"tool.start","callId":"a","toolName":"Read","summary":"src/a.ts"},{"kind":"tool.end","callId":"a","summary":"3 lines"},
     {"kind":"assistant.text","msgId":"2","text":"Do"},{"kind":"assistant.text","msgId":"2","text":"Done"},{"kind":"turn.end","n":1.5}]
    """#.utf8))
  #expect(HelperWork.text(events) == "Looking\n\n› Read\nsrc/a.ts\n3 lines\n\nDone")
}

@Test func toolsKeepTheirOldDefaults() throws {
  let dock = ToolsDock()
  #expect(dock.tools == [.files, .search, .git])
  let old = try JSONDecoder().decode(ToolsDock.self, from: Data(#"{"tools":["files"],"active":"files","visible":true}"#.utf8))
  #expect(old.active?.isProject == true && !ToolsDock.Tool.terminal.isProject)
}
