import Foundation

// Opt-in only. Extract just the CloudKit entitlements covered by this Mac provisioning profile.
let args = CommandLine.arguments
guard args.count == 6, ["Development","Production"].contains(args[4]), args[3].hasPrefix("iCloud.") else {
    fputs("Expected decoded profile, output, iCloud container, environment and Mac bundle ID.\n",stderr)
    exit(64)
}
let bytes = try Data(contentsOf:URL(fileURLWithPath:args[1]))
let identifier = "com.apple.application-identifier"
let team = "com.apple.developer.team-identifier"
let services = "com.apple.developer.icloud-services"
let containers = "com.apple.developer.icloud-container-identifiers"
let environment = "com.apple.developer.icloud-container-environment"
guard let plist = try PropertyListSerialization.propertyList(from:bytes,format:nil) as? [String:Any],
      let expires = plist["ExpirationDate"] as? Date, expires > Date(),
      let allowed = plist["Entitlements"] as? [String:Any],
      let app = allowed[identifier] as? String, app.split(separator:".",maxSplits:1).last == Substring(args[5]),
      let teamID = allowed[team] as? String, !teamID.isEmpty,
      let list = allowed[containers] as? [String], list.contains(args[3]),
      let supported = allowed[services] as? [String], supported.contains("CloudKit") || supported.contains("*"),
      (allowed[environment] as? [String])?.contains(args[4]) == true || (allowed[environment] as? String) == args[4]
else {
    fputs("CloudKit signing blocked. Check profile expiry, App ID, team, environment and iCloud container.\n",stderr)
    exit(65)
}
let values: [String:Any] = [identifier:app,team:teamID,services:["CloudKit"],containers:[args[3]],environment:args[4]]
let data = try PropertyListSerialization.data(fromPropertyList:values,format:.xml,options:0)
try data.write(to:URL(fileURLWithPath:args[2]),options:.atomic)
