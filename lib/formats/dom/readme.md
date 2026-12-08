# CSS and XML types

`formats/dom/css` defines CSS values used by `formats/css/stylesheet`, including
`CssBox` and `CssWhiteSpace`. The experimental typed HTML and SVG trees and
their `dom2element` conversion have been removed.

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
