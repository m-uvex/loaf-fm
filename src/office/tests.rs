use super::*;

/// A stored (uncompressed) zip with the given files.
fn package(files: &[(&str, &str)]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut central = Vec::new();
    for (name, body) in files {
        let sizes = [(body.len() as u32).to_le_bytes(); 2].concat();
        let name_len = (name.len() as u16).to_le_bytes();
        let at = (out.len() as u32).to_le_bytes();
        out.extend([0x50, 0x4b, 3, 4, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
        out.extend(&sizes);
        out.extend(name_len);
        out.extend([0; 2]);
        out.extend(name.as_bytes());
        out.extend(body.as_bytes());
        central.extend([0x50, 0x4b, 1, 2, 20, 0, 20, 0, 0, 0, 0, 0]);
        central.extend([0; 8]);
        central.extend(&sizes);
        central.extend(name_len);
        central.extend([0; 12]);
        central.extend(at);
        central.extend(name.as_bytes());
    }
    let start = out.len() as u32;
    let count = (files.len() as u16).to_le_bytes();
    out.extend(&central);
    out.extend([0x50, 0x4b, 5, 6, 0, 0, 0, 0]);
    out.extend(count);
    out.extend(count);
    out.extend((central.len() as u32).to_le_bytes());
    out.extend(start.to_le_bytes());
    out.extend([0, 0]);
    out
}

fn read_parts(files: &[(&str, &str)]) -> Office {
    let dir = std::env::temp_dir().join("loaf-office-none");
    let pack = Package {
        zip: Zip::from_bytes(package(files)).expect("zip"),
        dir: &dir,
    };
    if pack.zip.has("word/document.xml") {
        docx::read(&pack)
    } else if pack.zip.has("xl/workbook.xml") {
        sheet::read_xlsx(&pack)
    } else if pack.zip.has("ppt/presentation.xml") {
        pptx::read(&pack)
    } else {
        odf::read(&pack)
    }
    .expect("readable")
}

#[test]
fn word_styles_lists_and_tables() {
    let o = read_parts(&[
        (
            "word/styles.xml",
            r#"<w:styles><w:style w:type="paragraph" w:styleId="H1"><w:rPr><w:b/><w:sz w:val="48"/></w:rPr></w:style></w:styles>"#,
        ),
        (
            "word/numbering.xml",
            r#"<w:numbering><w:abstractNum w:abstractNumId="4"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1)"/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="4"/></w:num></w:numbering>"#,
        ),
        (
            "word/document.xml",
            r#"<w:document><w:body>
            <w:p><w:pPr><w:pStyle w:val="H1"/></w:pPr><w:r><w:t>Title &lt;1&gt;</w:t></w:r></w:p>
            <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>one</w:t></w:r></w:p>
            <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>two</w:t></w:r><w:del><w:r><w:t>gone</w:t></w:r></w:del></w:p>
            <w:tbl><w:tblGrid><w:gridCol w:w="1500"/><w:gridCol w:w="1500"/></w:tblGrid>
              <w:tr><w:tc><w:tcPr><w:vMerge w:val="restart"/></w:tcPr><w:p/></w:tc><w:tc><w:p/></w:tc></w:tr>
              <w:tr><w:tc><w:tcPr><w:vMerge/></w:tcPr><w:p/></w:tc><w:tc><w:p/></w:tc></w:tr></w:tbl>
            <w:p><w:r><w:br w:type="page"/></w:r></w:p>
            <w:p><w:r><w:t>second page</w:t></w:r></w:p>
            <w:sectPr><w:pgSz w:w="12240"/><w:pgMar w:left="1440"/></w:sectPr></w:body></w:document>"#,
        ),
    ]);
    assert_eq!(
        (o.kind.as_str(), o.page_width, o.margin),
        ("document", 816.0, 96.0)
    );
    assert_eq!(o.pages.len(), 2);
    let p = &o.pages[0];
    assert!(
        p.contains("font-weight:700;font-size:32px;\">Title &lt;1&gt;"),
        "{p}"
    );
    assert!(
        p.contains("1)\u{a0}\u{a0}") && p.contains("2)\u{a0}\u{a0}"),
        "{p}"
    );
    assert!(!p.contains("gone"));
    assert!(p.contains("rowspan=\"2\""), "{p}");
    assert!(o.pages[1].contains("second page"));
}

#[test]
fn excel_values_and_formats() {
    let o = read_parts(&[
        (
            "xl/workbook.xml",
            r#"<workbook><sheets><sheet name="Money" sheetId="1" r:id="r1"/></sheets></workbook>"#,
        ),
        (
            "xl/_rels/workbook.xml.rels",
            r#"<Relationships><Relationship Id="r1" Type="x/worksheet" Target="worksheets/s.xml"/></Relationships>"#,
        ),
        ("xl/sharedStrings.xml", "<sst><si><t>Rent</t></si></sst>"),
        (
            "xl/styles.xml",
            r##"<styleSheet><fonts><font/><font><b/></font></fonts><fills><fill/></fills><cellXfs><xf numFmtId="0"/><xf numFmtId="4" fontId="1"/></cellXfs></styleSheet>"##,
        ),
        (
            "xl/worksheets/s.xml",
            r#"<worksheet><sheetData><row r="2"><c r="B2" t="s"><v>0</v></c><c r="C2" s="1"><f>A1*2</f><v>1500</v></c></row></sheetData></worksheet>"#,
        ),
    ]);
    let s = &o.sheets[0];
    assert_eq!((s.name.as_str(), s.columns, s.rows.len()), ("Money", 3, 2));
    assert_eq!(s.rows[1][0].t, "Rent");
    let c = &s.rows[1][1];
    assert_eq!((c.t.as_str(), c.bold, c.align), ("1,500.00", true, "right"));
    assert_eq!(c.formula.as_deref(), Some("=A1*2"));
}

#[test]
fn powerpoint_inherits_from_the_layout() {
    let o = read_parts(&[
        (
            "ppt/presentation.xml",
            r#"<p:presentation><p:sldIdLst><p:sldId id="256" r:id="r1"/></p:sldIdLst><p:sldSz cx="9144000" cy="5143500"/></p:presentation>"#,
        ),
        (
            "ppt/_rels/presentation.xml.rels",
            r#"<R><Relationship Id="r1" Type="x/slide" Target="slides/s1.xml"/></R>"#,
        ),
        (
            "ppt/slides/s1.xml",
            r#"<p:sld><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="102030"/></a:solidFill></p:bgPr></p:bg><p:spTree><p:sp><p:nvSpPr><p:nvPr><p:ph type="ctrTitle"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:p><a:r><a:rPr b="1"/><a:t>Hi</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>"#,
        ),
        (
            "ppt/slides/_rels/s1.xml.rels",
            r#"<R><Relationship Id="r1" Type="x/slideLayout" Target="../slideLayouts/l1.xml"/></R>"#,
        ),
        (
            "ppt/slideLayouts/l1.xml",
            r#"<p:sldLayout><p:cSld><p:spTree><p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:spPr><a:xfrm><a:off x="952500" y="95250"/><a:ext cx="1905000" cy="952500"/></a:xfrm></p:spPr><p:txBody><a:bodyPr anchor="ctr"/><a:lstStyle><a:lvl1pPr algn="ctr"><a:defRPr sz="3600"/></a:lvl1pPr></a:lstStyle></p:txBody></p:sp></p:spTree></p:cSld></p:sldLayout>"#,
        ),
    ]);
    assert_eq!((o.slide_width, o.slide_height), (960.0, 540.0));
    let s = &o.slides[0];
    assert_eq!((s.back.as_str(), s.items.len()), ("#102030", 1));
    let i = &s.items[0];
    assert_eq!(
        (i.x, i.y, i.w, i.h, i.anchor),
        (100.0, 10.0, 200.0, 100.0, "middle")
    );
    assert!(
        i.html.contains("align=\"center\"") && i.html.contains("font-size:48px"),
        "{}",
        i.html
    );
}

#[test]
fn powerpoint_animations_and_transitions() {
    let effect = |class: &str, id: u8, sub: u8, node: &str, target: &str, inner: &str| {
        format!(
            r#"<p:par><p:cTn presetID="{id}" presetClass="{class}" presetSubtype="{sub}" nodeType="{node}"><p:stCondLst><p:cond delay="100"/></p:stCondLst><p:childTnLst><p:anim><p:cBhvr><p:cTn dur="500"/><p:tgtEl><p:spTgt spid="7">{target}</p:spTgt></p:tgtEl></p:cBhvr></p:anim>{inner}</p:childTnLst></p:cTn></p:par>"#
        )
    };
    let slide = format!(
        r#"<p:sld><p:cSld><p:spTree><p:grpSp><p:nvGrpSpPr><p:cNvPr id="7" name="g"/></p:nvGrpSpPr><p:grpSpPr/><p:sp><p:nvSpPr><p:cNvPr id="8" name="s"/></p:nvSpPr><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="952500" cy="952500"/></a:xfrm><a:prstGeom prst="rect"/><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></p:spPr></p:sp></p:grpSp></p:spTree></p:cSld>
        <mc:AlternateContent><mc:Choice><p:transition spd="slow" p14:dur="800" advTm="3000"><p:push dir="u"/></p:transition></mc:Choice><mc:Fallback><p:transition><p:fade/></p:transition></mc:Fallback></mc:AlternateContent>
        <p:timing><p:tnLst><p:par><p:cTn nodeType="tmRoot"><p:childTnLst><p:seq><p:cTn nodeType="mainSeq"><p:childTnLst>{}{}{}</p:childTnLst></p:cTn></p:seq></p:childTnLst></p:cTn></p:par></p:tnLst></p:timing></p:sld>"#,
        effect("entr", 2, 8, "clickEffect", "", ""),
        effect(
            "entr",
            10,
            0,
            "afterEffect",
            r#"<p:txEl><p:pRg st="1" end="2"/></p:txEl>"#,
            ""
        ),
        effect(
            "path",
            0,
            0,
            "withEffect",
            "",
            r#"<p:animMotion path="M 0 0 L 0.25 -0.1 E"/>"#
        ),
    );
    let o = read_parts(&[
        (
            "ppt/presentation.xml",
            r#"<p:presentation><p:sldIdLst><p:sldId id="256" r:id="r1"/></p:sldIdLst><p:sldSz cx="9144000" cy="5143500"/></p:presentation>"#,
        ),
        (
            "ppt/_rels/presentation.xml.rels",
            r#"<R><Relationship Id="r1" Type="x/slide" Target="slides/s1.xml"/></R>"#,
        ),
        ("ppt/slides/s1.xml", &slide),
    ]);
    let s = &o.slides[0];
    assert_eq!(s.items[0].ids, [8, 7]);
    let t = &s.transition;
    assert_eq!(
        (t.kind, t.dir.as_str(), t.dur, t.after),
        ("push", "u", 800.0, 3000.0)
    );
    let e = &s.effects;
    assert_eq!(e.len(), 3);
    assert_eq!((e[0].class, e[0].kind, e[0].start), ("in", "fly", "click"));
    assert_eq!(
        (e[0].shape, e[0].from, e[0].delay, e[0].dur),
        (7, 8, 100.0, 500.0)
    );
    assert_eq!(
        (e[1].kind, e[1].start, e[1].lines),
        ("fade", "after", Some([1, 2]))
    );
    assert_eq!((e[2].class, e[2].to), ("move", [0.25, -0.1]));
}

#[test]
fn opendocument_text_and_sheets() {
    let o = read_parts(&[(
        "content.xml",
        r##"<office:document-content><office:automatic-styles><style:style style:name="T1" style:family="text"><style:text-properties fo:font-weight="bold" fo:color="#ff0000"/></style:style></office:automatic-styles>
        <office:body><office:text><text:p>a<text:s text:c="2"/><text:span text:style-name="T1">b</text:span></text:p><text:list><text:list-item><text:p>item</text:p></text:list-item></text:list></office:text></office:body></office:document-content>"##,
    )]);
    assert!(
        o.pages[0].contains("font-weight:700;color:#ff0000;\">b"),
        "{}",
        o.pages[0]
    );
    assert!(o.pages[0].contains("•"));

    let o = read_parts(&[(
        "content.xml",
        r#"<office:document-content><office:body><office:spreadsheet><table:table table:name="S">
        <table:table-row><table:table-cell table:number-columns-repeated="2"/><table:table-cell office:value-type="float"><text:p>5</text:p></table:table-cell><table:table-cell table:number-columns-repeated="16381"/></table:table-row>
        <table:table-row table:number-rows-repeated="1048575"><table:table-cell table:number-columns-repeated="16384"/></table:table-row></table:table></office:spreadsheet></office:body></office:document-content>"#,
    )]);
    let s = &o.sheets[0];
    assert_eq!((s.columns, s.rows.len()), (3, 1));
    assert_eq!(
        (s.rows[0][0].c, s.rows[0][0].t.as_str(), s.rows[0][0].align),
        (2, "5", "right")
    );
}

#[test]
fn rtf_text() {
    let o = rtf::read(
        br"{\rtf1\ansi\ansicpg1254{\fonttbl{\f0 Arial;}}{\colortbl;\red255\green0\blue0;}\pard\qc\b Ba\'fel\'fdk\b0\par\pard\cf1 red \u351?\cf0  {\*\generator x;}end\par}",
    )
    .expect("readable");
    let p = &o.pages[0];
    assert!(
        p.contains("align=\"center\"") && p.contains("Başlık"),
        "{p}"
    );
    assert!(p.contains("color:#ff0000;\">red ş"), "{p}");
    assert!(
        p.contains("end") && !p.contains("Arial") && !p.contains("generator"),
        "{p}"
    );
    assert!(rtf::read(b"hello").is_err());
}

#[test]
fn damaged_files_end_in_an_error() {
    let f = std::env::temp_dir().join(format!("loaf-office-bad-{}.docx", std::process::id()));
    fs::write(&f, b"not a zip").unwrap();
    let o = open(&f);
    assert!(!o.ok && !o.error.is_empty());
    fs::write(&f, package(&[("word/document.xml", "<w:document")])).unwrap();
    assert!(!open(&f).ok);
    let _ = fs::remove_file(&f);
}
