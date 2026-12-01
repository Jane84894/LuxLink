import Foundation

if LuxLinkCLI.shouldRunCLI(arguments: CommandLine.arguments) {
    exit(LuxLinkCLI.run(arguments: CommandLine.arguments))
} else {
    LuxLinkApp.main()
}
