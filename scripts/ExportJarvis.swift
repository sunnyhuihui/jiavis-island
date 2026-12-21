// Run from the project root after editing the Jarvis 01 master. This offline
// exporter is optional. Neither the build nor the installed app needs WebKit.
import AppKit
import WebKit

_ = NSApplication.shared
let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
let origin = root.appendingPathComponent("docs/design/Jarvis-01.html")
let resources = root.appendingPathComponent("Resources")
let layers = resources.appendingPathComponent("Jarvis01")
let source = try String(contentsOf:origin, encoding:.utf8)
let settings = WKWebViewConfiguration()
settings.websiteDataStore = .nonPersistent()
let web = WKWebView(frame:.zero,configuration:settings)

final class Exporter: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A compact transparent stack for each character. The icon uses the
        // full-size composition with the proportions from the master.
        webView.evaluateJavaScript("""
        (() => {
          const files={};
          for(const [name,small] of [['jarvis',false],['buddy',true]]){
            for(const part of ['day','night','work','sleep','wait']){
              let body=part==='day'||part==='night', c=canvas(192);
              const g=c.getContext('2d');
              g.imageSmoothingQuality='high';
              character(g,96,96,192,small,{...initial,night:part==='night',mode:body?'work':part},
                        0,null,body?'body':'face');
              files[name+'-'+part]=c.toDataURL();
            }
          }
          let icon=canvas(1536,1024);
          paintScene(icon.getContext('2d'),1536,1024,initial,0,null,false,!initial.duo);
          files.Jarvis01=icon.toDataURL();
          return files;
        })()
        """) { data,error in
            if let error { print(error); exit(1) }
            guard let images = data as? [String:String], images.count == 11 else { exit(1) }
            do {
                try FileManager.default.createDirectory(at:layers,withIntermediateDirectories:true)
                for (name,uri) in images {
                    guard let png = Data(base64Encoded:String(uri.dropFirst("data:image/png;base64,".count))),
                          NSBitmapImageRep(data:png) != nil else { throw CocoaError(.fileReadCorruptFile) }
                    let folder = name == "Jarvis01" ? resources : layers
                    try png.write(to:folder.appendingPathComponent(name+".png"),options:.atomic)
                }
                print("Jarvis 01 · exported two characters, ten layers and one icon master")
                exit(0)
            } catch { print(error); exit(1) }
        }
    }
}
let exporter = Exporter()
web.navigationDelegate = exporter
web.loadHTMLString(source,baseURL:nil)
RunLoop.main.run(until:Date().addingTimeInterval(30))
exit(1)
