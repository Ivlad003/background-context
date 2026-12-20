import WebKit

enum WorkEnvironment:String,CaseIterable {case sandbox="Sandbox", staging="Staging", production="Production"}

struct WorkScope:Equatable {
    let start:URL
    let site:String
    var readOnly:Bool {site.isEmpty}
    let environment:WorkEnvironment
    let heading:String
    let id=UUID()
    var folder:String {
        let path=start.path(percentEncoded:false)
        return String(path.prefix(through:path.lastIndex(of:"/")!))
    }
    init(_ raw:String,site:String,environment:WorkEnvironment,heading:String="") throws {
        guard let target=URL(string:raw.trimmed),let url=target.path.isEmpty ? URL(string:raw.trimmed+"/") : target,Self.valid(url),
              (site.isEmpty && heading.isEmpty || site.range(of:#"^[A-Za-z0-9_-]{1,48}$"#,options:.regularExpression) != nil),
              !ResearchText.sensitive(site) else {throw UIError("Потрібні адреса HTTPS без параметрів і короткий ідентифікатор сайту.")}
        if !heading.isEmpty {
            let words=heading.split(whereSeparator:{!$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_"}).map(String.init)
            guard heading.count<=120, !ResearchText.sensitive(heading),words.contains(site),words.contains(environment.rawValue),
                  !WorkEnvironment.allCases.contains(where:{$0 != environment && heading.localizedCaseInsensitiveContains($0.rawValue)}) else {
                throw UIError("Скопіюйте точний видимий заголовок з ID сайту й позначкою Sandbox, Staging або Production.")
            }
        }
        self.start=url;self.site=site;self.environment=environment;self.heading=heading
    }
    static func valid(_ url:URL)->Bool {
        guard let host=url.host,!host.isEmpty, url.user==nil,url.password==nil,url.query==nil,url.fragment==nil,
              (url.scheme=="https" && (url.port==nil || url.port==443)) ||
              (url.scheme=="http" && host=="127.0.0.1" && (url.port ?? 0)>1023),
              !url.path.isEmpty,url.absoluteString.count<512,!url.absoluteString.contains("%"),
              !url.path.contains("//"),!url.path.contains(".."),!ResearchText.sensitive(url.path),
              url.path.range(of:#"^/[A-Za-z0-9/_.-]*$"#,options:.regularExpression) != nil else {return false}
        return !["logout","signout","delete","remove","save","apply","submit","payment","reset","disable","enable","publish","commit","send"].contains(where:url.path.lowercased().contains) || ["save","savepreferences","savesettings"].contains(url.lastPathComponent.lowercased())
    }
    func allows(_ url:URL)->Bool {
        Self.valid(url) && url.scheme==start.scheme && url.host==start.host && url.port==start.port && url.path.hasPrefix(folder)
    }
    func readable(_ url:URL)->Bool {
        let path=url.path.lowercased()
        guard allows(url), !["logout","signout","delete","create","remove","update","apply","submit","order","payment",
                              "send","action","install","save","reset","disable","enable","export","download","publish","run","commit"].contains(where:path.contains) else {return false}
        return ["guide","help","article","docs","manual","settings","preferences","view","details","search","catalog","policy","faq","index","overview","support"].contains(where:path.contains)
    }
}

struct PageField:Equatable,Decodable {
    let key:String
    let old:String
    let choices:[String]
    let action:String
}
struct PageData:Decodable {
    struct Link:Decodable {let href:String;let label:String}
    let address:String
    let site:String
    let environment:String
    let lines:[String]
    let links:[Link]
    let fields:[PageField]
    let nonce:String
}
struct WebPlan:Equatable,Identifiable {
    let id=UUID()
    let scope:WorkScope
    let address:URL
    let field:PageField
    let value:String
    let nonce:String
    let created=Date()
}

/// Scripts are constants in a private content world. The page cannot supply executable code.
enum WorkDOM {
    static let facts = #"""
    const visible = el => el && !el.closest('[hidden],[inert],[aria-hidden=true]') && el.getClientRects().length>0 &&
        getComputedStyle(el).visibility==='visible' && el.checkVisibility({opacityProperty:true,visibilityProperty:true});
    const valid = s => typeof s==='string' && /^[A-Za-z0-9_ -]{1,48}$/.test(s);
    const clean = e => (e.innerText||'').trim().replace(/\s+/g,' ').slice(0,420);
    const meta = name => {
        const items=Array.from(document.querySelectorAll('meta[name="'+name+'"]')).map(x=>x.content);
        const marker=document.body.getAttribute('data-'+name);
        if(marker)items.push(marker);
        return items.length && items.every(x=>x===items[0] && valid(x)) ? items[0] : '';
    };
    let site=meta('site'), environment=meta('environment');
    if(typeof binding==='string' && binding.length){
        const rows=Array.from(document.querySelectorAll('h1,h2,h3,[role=heading]')).filter(visible).map(clean);
        const invalidMeta=(!site && document.querySelector('meta[name=site],body[data-site]')) ||
            (!environment && document.querySelector('meta[name=environment],body[data-environment]'));
        const conflicting=invalidMeta || rows.some(text=>['Sandbox','Staging','Production'].some(v=>v!==env && text.toLowerCase().includes(v.toLowerCase())));
        if(conflicting || rows.filter(s=>s===binding).length!==1 || (site && site!==siteID) || (environment && environment!==env))
            throw Error('scope');
        site=siteID;environment=env;
    }
    if(!globalThis.bcPageID)globalThis.bcPageID=crypto.randomUUID();
    const nonce=globalThis.bcPageID;
    const safeFields=['PageSize','pageSize','SearchResultPageSize','ProductsPerPage','GridPageSize','ItemsPerPage',
                      'DefaultSortOrder','ShowOutOfStock','ShowRatings','ShowAvailability','DisplayMode'];
    const forms=[];
    for(const form of Array.from(document.forms).slice(0,32)){
        if(form.method!=='post' || form.target || form.enctype!=='application/x-www-form-urlencoded' ||
           form.hasAttribute('onsubmit') || form.hasAttribute('data-autosave'))continue;
        const inputs=Array.from(form.elements);
        if(inputs.length>6)continue;
        // Browser submits its own anti-forgery controls. Never read their values.
        const controls=inputs.filter(e=>!(e.tagName==='INPUT' && e.type==='hidden' &&
            /^(?:_csrf|csrf_token|csrf_token_id|csrfToken|authenticity_token|__RequestVerificationToken)$/i.test(e.name)));
        const selects=controls.filter(e=>e.tagName==='SELECT');
        const saves=controls.filter(e=>e.type==='submit' && visible(e) && !e.disabled);
        if(selects.length!==1 || saves.length!==1 || controls.length!==2)continue;
        const el=selects[0], save=saves[0];
        if(!visible(el)||el.disabled||el.multiple||!safeFields.includes(el.name)||el.hasAttribute('onchange') ||
           el.hasAttribute('data-autosave')||save.name||save.hasAttribute('formaction')||save.hasAttribute('formmethod')||
           save.hasAttribute('formtarget')||save.hasAttribute('formenctype')||save.hasAttribute('onclick')||
           !/^(save|apply|зберегти|застосувати)$/iu.test((save.innerText||save.value||'').trim()))continue;
        const choices=Array.from(el.options).filter(o=>!o.disabled).map(o=>o.value);
        if(choices.length<2||choices.length>80||!choices.every(valid)||!choices.includes(el.value)||
           new Set(choices).size!==choices.length)continue;
        forms.push({el,save,info:{key:el.name,old:el.value,choices,action:form.action}});
    }
    """#
    static let snapshot = facts + #"""
    const lines=Array.from(document.querySelectorAll('main h1,main h2,main p,main li,article p,article h2,body>p,body>h1,td'))
      .slice(0,200).filter(e=>visible(e)&&!e.closest('form,[contenteditable],nav')&&!e.querySelector('input,textarea,select')).map(clean).filter(Boolean);
    const links=Array.from(document.links).slice(0,80).filter(e=>visible(e)&&!e.target&&!e.download&&!e.hasAttribute('onclick')&&!e.hasAttribute('ping'))
      .map(e=>({label:clean(e),href:e.href})).filter(e=>e.href.length<=512 && e.label.length>0);
    return JSON.stringify({address:location.href,site,environment,lines,links,fields:forms.map(e=>e.info),nonce});
    """#
    static let follow = facts + #"""
    if(location.href!==page || nonce!==expected) return false;
    const a=Array.from(document.links).filter(e=>visible(e)&&e.href===target&&clean(e)===caption&&
        !e.target&&!e.hasAttribute('download')&&!e.hasAttribute('onclick')&&!e.hasAttribute('ping'));
    if(a.length!==1) return false;
    a[0].click();return true;
    """#
    static let commit = facts + #"""
    if(location.href!==page || nonce!==expected || site!==siteID || environment!==env)return false;
    const list=forms.filter(x=>x.info.key===key);
    if(list.length!==1)return false;
    const {el,save,info}=list[0];
    if(info.action!==endpoint || info.old!==before || !info.choices.includes(after) ||
       JSON.stringify(info.choices)!==JSON.stringify(choices) || before===after)return false;
    el.value=after;
    if(el.value!==after){el.value=before;return false;}
    save.click();return true;
    """#
}
