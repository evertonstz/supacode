import Foundation
import Testing

@testable import supacode

/// Wire-shape tests for the Muxy remote protocol. The Muxy iOS app produces and
/// consumes these exact JSON shapes, so these tests pin the envelope, the
/// discriminator strings, and the base64 encoding of terminal bytes.
struct MuxyProtocolCodecTests {
  @Test func decodesAuthenticateDeviceRequestFromDocumentedJSON() throws {
    let json = """
      {
        "type": "request",
        "payload": {
          "id": "1",
          "method": "authenticateDevice",
          "params": {
            "type": "authenticateDevice",
            "value": {
              "deviceID": "2F8D1F9F-E065-4F62-AF30-8C4B3D0BFC53",
              "deviceName": "Pixel 9",
              "token": "random-secret-token"
            }
          }
        }
      }
      """
    let message = try MuxyCodec.decode(Data(json.utf8))
    guard case .request(let request) = message else {
      Issue.record("Expected a request message")
      return
    }
    #expect(request.id == "1")
    #expect(request.method == .authenticateDevice)
    guard case .authenticateDevice(let params) = request.params else {
      Issue.record("Expected authenticateDevice params")
      return
    }
    #expect(params.deviceID == UUID(uuidString: "2F8D1F9F-E065-4F62-AF30-8C4B3D0BFC53"))
    #expect(params.deviceName == "Pixel 9")
    #expect(params.token == "random-secret-token")
  }

  @Test func encodesPairingResponseWithExactDiscriminators() throws {
    let clientID = UUID()
    let response = MuxyResponse(
      id: "req-9",
      result: .pairing(
        PairingResultDTO(
          clientID: clientID,
          deviceName: "Pixel 9",
          themeFg: nil,
          themeBg: nil,
          themePalette: nil
        ))
    )
    let data = try MuxyCodec.encode(.response(response))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["type"] as? String == "response")
    let payload = try #require(object["payload"] as? [String: Any])
    #expect(payload["id"] as? String == "req-9")
    #expect(payload["error"] == nil)
    let result = try #require(payload["result"] as? [String: Any])
    #expect(result["type"] as? String == "pairing")
    let value = try #require(result["value"] as? [String: Any])
    #expect(value["clientID"] as? String == clientID.uuidString)
    #expect(value["deviceName"] as? String == "Pixel 9")
    #expect(value["themeFg"] == nil)
  }

  @Test func encodesErrorResponseWithoutResult() throws {
    let data = try MuxyCodec.encode(.response(MuxyResponse(id: "r", error: .unauthorized)))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let payload = try #require(object["payload"] as? [String: Any])
    #expect(payload["result"] == nil)
    let error = try #require(payload["error"] as? [String: Any])
    #expect(error["code"] as? Int == 401)
    #expect(error["message"] as? String == "Authentication required")
  }

  @Test func terminalOutputEventCarriesBase64BytesAndMatchingDiscriminators() throws {
    let paneID = UUID()
    let bytes = Data("hello \u{1B}[31mworld".utf8)
    let event = MuxyEvent(
      event: .terminalOutput,
      data: .terminalOutput(TerminalOutputEventDTO(paneID: paneID, bytes: bytes))
    )
    let data = try MuxyCodec.encode(.event(event))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["type"] as? String == "event")
    let payload = try #require(object["payload"] as? [String: Any])
    #expect(payload["event"] as? String == "terminalOutput")
    let eventData = try #require(payload["data"] as? [String: Any])
    #expect(eventData["type"] as? String == "terminalOutput")
    let value = try #require(eventData["value"] as? [String: Any])
    #expect(value["paneID"] as? String == paneID.uuidString)
    #expect(value["bytes"] as? String == bytes.base64EncodedString())
  }

  @Test func requestRoundTripsForParameterlessMethod() throws {
    let data = try MuxyCodec.encode(.request(MuxyRequest(id: "5", method: .listProjects)))
    let decoded = try MuxyCodec.decode(data)
    guard case .request(let request) = decoded else {
      Issue.record("Expected a request message")
      return
    }
    #expect(request.method == .listProjects)
    #expect(request.params == nil)
  }

  @Test func workspaceResultRoundTripsRecursiveSplitTree() throws {
    let projectID = UUID()
    let worktreeID = UUID()
    let areaID = UUID()
    let paneID = UUID()
    let tab = TabDTO(id: paneID, kind: .terminal, title: "zsh", isPinned: false, paneID: paneID)
    let area = TabAreaDTO(id: areaID, projectPath: "/tmp/repo", tabs: [tab], activeTabID: paneID)
    let workspace = WorkspaceDTO(
      projectID: projectID,
      worktreeID: worktreeID,
      focusedAreaID: areaID,
      root: .tabArea(area)
    )
    let data = try MuxyCodec.encode(
      .response(MuxyResponse(id: "w", result: .workspace(workspace)))
    )
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let payload = try #require(object["payload"] as? [String: Any])
    let result = try #require(payload["result"] as? [String: Any])
    #expect(result["type"] as? String == "workspace")
    let value = try #require(result["value"] as? [String: Any])
    let root = try #require(value["root"] as? [String: Any])
    #expect(root["type"] as? String == "tabArea")
    let rootArea = try #require(root["tabArea"] as? [String: Any])
    let tabs = try #require(rootArea["tabs"] as? [[String: Any]])
    #expect(tabs.first?["kind"] as? String == "terminal")
    #expect(tabs.first?["paneID"] as? String == paneID.uuidString)

    let roundTripped = try MuxyCodec.decode(data)
    guard case .response(let decoded) = roundTripped,
      case .workspace(let decodedWorkspace) = decoded.result
    else {
      Issue.record("Expected a workspace response")
      return
    }
    #expect(decodedWorkspace.projectID == projectID)
  }
}
