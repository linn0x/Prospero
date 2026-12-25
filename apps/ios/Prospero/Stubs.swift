import ProsperoKit
import SwiftUI

// Pages that are not written yet.
struct FilesScreen: View { var computer: Computer; var sid: String; var path: String; var body: some View { Text(path) } }
struct PreviewScreen: View { var computer: Computer; var sid: String; var path: String; var line: Int?; var body: some View { Text(path) } }
struct GitScreen: View { var computer: Computer; var sid: String; var body: some View { Text(sid) } }
struct ComputerScreen: View { var computer: Computer; var body: some View { Text(computer.paired.host.name) } }
struct SettingsScreen: View { var body: some View { Text("设置") } }
