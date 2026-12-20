import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The fixed 8 × 9 Codex layout. No scripts, remote URLs, animations from JSON or external references.
struct PetAtlas: @unchecked Sendable {
    struct Package:Codable {
        let name:String
        let image:Data
    }
    private struct Manifest:Decodable {
        var displayName:String
        var spritesheetPath:String
    }
    let name:String
    let image:CGImage
    static let size=CGSize(width:1536,height:1872)
    private static let limit=12*1024*1024
    static let invalid=UIError("Виберіть pet.json із локальним зображенням або прозорий PNG чи WebP 1536 × 1872.")
    static func file(_ directory:URL)->URL {directory.appending(path:"pet-art.plist")}

    private static func read(_ file:URL,limit:Int) throws -> Data {
        guard file.isFileURL, (try? file.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal)==true else {throw invalid}
        let fd=Darwin.open(file.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else {throw invalid}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? handle.close()}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,
              info.st_size>0,info.st_size<=limit,
              let data=try handle.read(upToCount:limit+1),data.count==info.st_size else {throw invalid}
        return data
    }
    static func package(from url:URL) throws ->Package {
        var sheet=url
        var label=url.deletingPathExtension().lastPathComponent
        if url.lastPathComponent=="pet.json" {
            let pet=try JSONDecoder().decode(Manifest.self,from:read(url,limit:32768))
            let filename=pet.spritesheetPath
            guard filename.range(of:#"\A[A-Za-z0-9_-][A-Za-z0-9._ -]{0,99}\.(?:png|webp)\z"#,options:[.regularExpression,.caseInsensitive]) != nil else {throw invalid}
            sheet=url.deletingLastPathComponent().appendingPathComponent(filename)
            label=pet.displayName
        }
        guard ["webp","png"].contains(sheet.pathExtension.lowercased()) else {throw invalid}
        let safe=String(label.unicodeScalars.filter{CharacterSet.alphanumerics.contains($0) || " -_’".unicodeScalars.contains($0)}.prefix(36)).trimmed
        return Package(name:safe.isEmpty ? "Мій Pet" : safe,image:try read(sheet,limit:limit))
    }
    init(_ package:Package) throws {
        guard package.image.count<=Self.limit,
              let source=CGImageSourceCreateWithData(package.image as CFData,nil),
              let type=CGImageSourceGetType(source),[UTType.png.identifier,UTType.webP.identifier].contains(type as String),
              CGImageSourceGetCount(source)==1,
              let meta=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [String:Any],
              meta[kCGImagePropertyPixelWidth as String] as? Int == 1536,
              meta[kCGImagePropertyPixelHeight as String] as? Int == 1872,
              let decoded=CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
              decoded.width==1536,decoded.height==1872,
              [.first,.last,.premultipliedFirst,.premultipliedLast].contains(decoded.alphaInfo),
              let first=decoded.cropping(to:CGRect(x:0,y:0,width:192,height:208)),
              let mask=CGContext(data:nil,width:192,height:208,bitsPerComponent:8,bytesPerRow:192*4,
                                 space:CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels=mask.data else {throw Self.invalid}
        mask.setBlendMode(.copy)
        mask.draw(first,in:CGRect(x:0,y:0,width:192,height:208))
        let hasFigure=withExtendedLifetime(mask) {
            let alpha=stride(from:3,to:192*208*4,by:4).lazy.map {pixels.load(fromByteOffset:$0,as:UInt8.self)}
            return alpha.contains(0) && alpha.contains(where:{$0>0})
        }
        guard hasFigure else {throw Self.invalid}
        name=package.name;image=decoded
    }
    func frame(row:Int,column:Int)->CGImage? {
        guard (0..<9).contains(row),(0..<8).contains(column) else {return nil}
        return image.cropping(to:CGRect(x:column*192,y:row*208,width:192,height:208))
    }
    static func install(_ url:URL,at directory:URL) throws ->PetAtlas {
        let package=try package(from:url)
        let atlas=try PetAtlas(package)
        let fm=FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let destination=file(directory)
        let bytes=try PropertyListEncoder().encode(package)
        try bytes.write(to:destination,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:destination.path)
        return atlas
    }
    static func load(at directory:URL) throws ->PetAtlas {
        let bytes=try read(file(directory),limit:limit+65536)
        return try PetAtlas(PropertyListDecoder().decode(Package.self,from:bytes))
    }
}

extension Assistant {
    func loadPetIfNeeded(){
        guard petAtlas==nil,!petImporting else {return}
        let directory=archive.directory,token=UUID()
        guard FileManager.default.fileExists(atPath:PetAtlas.file(directory).path) else {return}
        petLoadID=token
        Task { [weak self] in
            let art=await Task.detached(priority:.utility){try? PetAtlas.load(at:directory)}.value
            guard let self,self.petLoadID==token else {return}
            self.petAtlas=art
            if art==nil && self.prefs.petStyle == .custom {self.notice="Не вдалося відкрити збереженого Pet. Повторіть імпорт."}
        }
    }
    func importPet(){
        guard !pickingFiles,!petImporting,!interfaceOnly,!active,!busy,!continuous,!loadingVoice,!locked,layout == .pet else {return}
        let picker=NSOpenPanel()
        picker.title="Імпортувати персонажа"
        picker.message="Виберіть pet.json або файл PNG чи WebP розміром 1536 × 1872. Попередню локальну копію в Background Context буде замінено."
        picker.prompt="Імпортувати"
        picker.allowedContentTypes=[.json,.png,.webP]
        picker.canChooseFiles=true;picker.canChooseDirectories=false;picker.allowsMultipleSelection=false
        picker.resolvesAliases=false;picker.level = .floating
        petPicker=picker;pickingFiles=true
        NSApp.activate(ignoringOtherApps:true)
        picker.begin { [weak self,weak picker] answer in
            guard let self,let picker,self.petPicker===picker else {return}
            self.pickingFiles=false;self.petPicker=nil
            guard answer == .OK,let url=picker.url else {return}
            self.petImporting=true
            let directory=self.archive.directory,token=UUID()
            self.petLoadID=token
            Task {
                defer {self.petImporting=false}
                do {
                    let atlas=try await Task.detached(priority:.userInitiated){try PetAtlas.install(url,at:directory)}.value
                    guard self.petLoadID==token else {return}
                    self.petAtlas=atlas;self.prefs.petStyle = .custom
                } catch {
                    let alert=NSAlert()
                    alert.messageText="Не вдалося імпортувати Pet"
                    alert.informativeText=PetAtlas.invalid.localizedDescription
                    alert.runModal()
                }
            }
        }
    }
}
