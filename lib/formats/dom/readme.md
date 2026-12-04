# DOM structures

These types model the HTML DOM. `dom2element` converts an `EDom` to an `Element`.
The typed DOM no longer has a built-in markup serializer.

`EIFrame.sandbox` is a token list. Previously, `dom2element` omitted `sandbox`
when the string was `""`. The same `EIFrame` still compiles, but now produces
`sandbox=""`, which applies all sandbox restrictions. Enabled iframe permission
flags become attributes; disabled flags are omitted. `src` and `srcdoc` remain
data. A renderer must decide which sources, inline documents and permissions it
accepts before displaying an `Element`.

To model an iframe with no `sandbox` attribute, compose the parent at the
`Element` layer: use an `EGeneric` iframe with that attribute omitted and
convert any typed siblings with `dom2element`. `EGeneric` is an `Element`,
not an `EDom`, so it cannot replace an `EIFrame` inside `eBody`'s `[EDom]`
children. There is no typed `EIFrame` value that omits the attribute.

Import `formats/dom/xml` for `IXmlNode` and its constructors. `formats/dom/render`
is a deprecated import path for those types. To convert an ordinary `XmlNode`
to `IXmlNode`, use `xml2ixml` from `formats/dom/conversion/xml2string`.

`formats/dom/assign` provides `materialRAssign` for assigning a `Material` to
an HTML stage and `removeHtmlRValue` for removing a path from it. It also
continues to expose `xml2ixml` through its imports.

After having used these, it turns out they are really verbose and not that helpful.

TODO:
- Figure out a better way to do this.

- Replace events QExp with lambdas. Can events be considered as structures, or RAssigns?
  They probably can. Decide which is better.
  
- Complete the types and conversions

- Add FRP version for interactives

- Add default constructors for each element to make code easier

- Add helpers without crazy amount of parameters:
  Define what parameters are commonly used, and have sane defaults for others:

  // EP(html : string, children : [EDom], style : CssValues, attributes : GlobalAttributes, events : [DomEvent])

	// Easy:
	eP(html : string) -> EP;
	// Use:
	EP(eP("Hello world") with children = [whatever]);

- Add converters to/from lvalue:
	html.body.p = "Hello world"
	html.body.p.style = "Bold"

  is the same as

	  EHtml(EBody(EP("Hello world", style=Bold)))

  in some shape or form.

- Add "extraction" function which takes the real DOM or an lvalue, and returns EDom?
