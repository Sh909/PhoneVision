import Foundation
import CoreMediaIO

// Entry point of the PhoneVision camera system extension.
let providerSource = ProviderSource(clientQueue: nil)
CMIOExtensionProvider.startService(provider: providerSource.provider)
CFRunLoopRun()
