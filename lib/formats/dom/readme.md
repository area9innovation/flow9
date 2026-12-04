# DOM structures

These types model the HTML DOM. `dom2element` converts an `EDom` to an `Element`.
The typed DOM no longer has a built-in markup serializer.

Import `formats/dom/xml` for `IXmlNode` and its constructors. `formats/dom/render`
is a deprecated import path for those types. To convert an ordinary `XmlNode`
to `IXmlNode`, use `xml2ixml` from `formats/dom/conversion/xml2string`.

`formats/dom/assign` is a compatibility import for the Material, reducer and
XML APIs. Its path-based `materialRAssign` and `removeHtmlRValue` functions
have been removed. To place a Material in an HTML stage, give its DOM container
a class unique within the stage. In
[`test_html_stage.flow`](../../material/tests/test_html_stage.flow), `assignClip`
attaches a caller-owned display group to that slot. The rendered form's clips
are children of the group.

For replacement or teardown, remove the old form's clips with
`removeChild(group, clip)` and run `applyall(rendered.disposers)` once. A
replacement form can use the same group. To delete the DOM slot, keep its
container and its actual parent (the stage for a top-level slot) and call
`removeElementChild(parent, container)`. Removing the DOM node alone neither
detaches the display clips nor runs the form's disposers. The stage has no
path-delete or unassign operation; the empty group remains assigned until the
class is reassigned or the stage is torn down. Callers control sibling order
with `appendChild` or `insertBefore`. To preserve the old pruning behavior,
walk back up the saved parents: remove each owned container while
`getElementChildren(container)` is empty, stopping at the first nonempty
container or the stage.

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
