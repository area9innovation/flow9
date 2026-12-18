*Css support.*
======

We have basic CSS support in Tropic. The idea is to use standard CSS syntax and features as much as possible,
where applicable in Tropic. See the Tropic documentation for how to use this feature in Tropic. This document
outlines what parts of CSS we support.

* [Usage](#usage)
* [List of supported properties](#list_of_supported_properties)
* [Selectors and inherit](#selectors)

<h2 id=usage>Usage</h2>

To parse a css stylesheet from a string use the `parseCss` method. The result is a Stylesheet struct:

	Stylesheet(styles : Tree<string, StyleWithSelectors>);

which contains a map from the name of the style to the styles, as well as modifications for each selector. 
A CSS selector is basically different variations, and is used for "hover", "pressed" and similar states.

	StyleWithSelectors(style : CssStyle, selectors : Tree<string, CssStyle>);

The `style` fields contains properties of css style itself. Inside selectors tree all properties for every 
selector stored.

Here is an example:

	cssString = ".sample1
	{
		font-family:Calibri sans-serif;
		font-size:48.0pt;
		font-background:blue;
		color:grey;
		background:blue;
	}
	.sample2
	{
		width:150px;
		height: 104px;
		background:red;
	}";

	sheet = parseCss(cssString);

### Constructing and merging styles

`CssStyle.border` is still a `[GraphicsStyle]` ready to render. When combining styles,
`mergeCssStyle(earlier, later)` also uses `later.borderMode`:

| `borderMode` | Effect on the earlier border |
| --- | --- |
| `CssBorderFromValue()` (the `defCssStyle` default) | Replace it if a border value is present (renderable graphics or a stored hidden width); otherwise keep it. |
| `CssBorderReplace()` | Replace it, even with `[]`. A manual empty replacement resets the stored width. |
| `CssBorderColorOnly()` | Apply the `border-color` stroke and keep the earlier width. |
| `CssBorderClears(paint, width)` | Full replacement that remembers which properties to clear on earlier named graphics. `border:inherit` clears both; a subsequent color keeps the width reset. |
| `CssBorderCurrentColor(mode, source)` | Use the wrapped merge mode and resolve `currentColor` against the merged `.color` (black when unspecified). The parser keeps the original border term so a later foreground change also updates gradient stops. |

`border:5px solid transparent` emits neither a stroke nor a `StrokeWidth`.
The parser keeps its width in `.svgExtra` with the transparent color and uses
`CssBorderFromValue()` to restore it when a subsequent color is applied. This
keeps other graphics (such as an independent SVG stroke) at their own width.
An explicit unitless zero alongside a color is a zero width, in any order;
`border:5px solid 0` and `border-color:0` still specify numeric black.
Two explicit colors invalidate the shorthand. A signed border number must
have one attached sign: `-0e1` is valid, while `-+0e1` and `- 0` are not.

When named `TStyle` layers are used on graphics, the border width stays at the
layer that supplied it. For example, `.item{border:5px solid transparent}` followed by
`.selected{border-color:blue}` draws blue at 5px. A separate named layer with
`border:solid blue` supplies paint but no graphics width, so it also uses the
earlier width. Within a single selector, the same shorthand replaces the
earlier border, including its width. Explicit graphics between named layers
keep their order. A later standalone `StrokeWidth(2.0)` can make a zero-width
border visible; otherwise that border supplies neither paint nor width to a
separate SVG stroke. The last graphics width wins: a width supplied alongside
an SVG stroke belongs to that stroke and supersedes any earlier standalone
width. Paint without a width leaves the previous width in effect.

Ordinary named layers contribute solid strokes and line gradients separately,
just like explicit graphics: Qt uses the line gradient when both are present.
`border-color` replaces earlier named paints of either kind. `border:inherit`
clears those paints **and** the stored named width, including when a color is
applied in the same selector. A widthless transparent paint only hides the
border; a later color can still use the earlier width.
`border-color:transparent` removes the existing solid or gradient paint while
retaining the width and any independent stroke opacity. A later color can then
paint at that width. An independently parsed transparent longhand records its
color under the `"border-color"` key in `.svgExtra` so `mergeCssStyle` can apply it;
an ordinary empty border still means unspecified under `CssBorderFromValue()`.

Positional `CssStyle` constructors now take **34 arguments**: the original 33 in the
same order, followed by `borderMode : CssBorderMode` after `isDirectionRTL`. Append
`CssBorderFromValue()` to preserve the previous behavior for manually constructed styles.
Named updates to `defCssStyle` need no extra argument. Updating an unrelated field on
a parsed style preserves its mode. To **replace** the whole border on a parsed style
(including one produced by `border-color` alone), set both fields:

	replacement = CssStyle(parsed with border=[Stroke(255)], borderMode=CssBorderReplace());

Merging `replacement` over a 5px border gives a blue stroke at the default width of 1px.
Use `border=[]` with the same mode to clear it, even when the source style
contains a transparent color or a saved hidden width in `.svgExtra`.

For SVG paint, use `cssStyleFill(style)`: `Some(0)` paints black, any other
`Some(rgb)` paints that color, and `None()` has no fill color. The positional
`.fill : int` field and its legacy manual default remain unchanged. Parsed
styles retain the explicit zero-valued fill, `none` or `currentColor` in
`.svgExtra` so it survives the cascade. Invalid declarations leave the previous
paint intact. To replace a bound fill manually, remove the `"fill"` key from
`.svgExtra` when setting a nonzero `.fill`. For explicit black on a style `s`,
set **both** the numeric fill and its presence marker:

	black = CssStyle(s with fill=0, svgExtra=setTree(s.svgExtra, "fill", CssInt(0)));

This replaces an existing nonblack or `currentColor` fill and remains black
after a subsequent foreground merge. Exhaustive switches on `CssBorderMode`
should handle `CssBorderClears(paint, width)` and `CssBorderCurrentColor(mode, source)`.

### Reading raw CSS terms

Switches that enumerate the concrete variants of `CssTerm`, `CssAtom` or `CssUnaryTerm`
must add `CssDimension(value, unit)` unless an existing branch already covers it.
For example, a `CssTerm` switch with `CssAtom()` and `CssList(__)` is still exhaustive:
`CssAtom()` covers `CssDimension`. A `default` branch also covers the new case.

In `CssDimension`, `value : CssNumericLiteral` is the number and `unit : string`
is the attached suffix with its original spelling. For example, the `1rem` in
`border:1rem solid blue` is now `CssDimension(CssInt(1), "rem")` rather than two
terms, `CssInt(1)` and `CssName("rem")`. Attached `px`, `pt` and `em` still use
`CssPx`, `CssPt` and `CssEm`; the numeric grammar for other properties is unchanged.
The `fill` and `color` properties validate `rgb()` channels with the same RGB
grammar as border gradients before building their ordinary `CssStruct`/`CssList`
terms. Scalar paints additionally accept a fourth comma-separated alpha number
or percentage, as in `rgb(0,128,128,0.5)`. The raw list retains the alpha;
the RGB-only paint uses the first three channels.

`CssHexInt(s : string)` keeps its constructor, but hash tokens retain their `#`:
`#0aBC` gives `CssHexInt("#0aBC")`, while `0x0aBC` gives `CssHexInt("0aBC")`.

<h2 id=list_of_supported_properties>List of currently supported css properties</h2>

* [font-family](#font_family)
* [font-size](#font_size)
* [letter-spacing](#letter_spacing)
* [font-background](#font_background)
* [font-weight](#font_weight)
* [font-style](#font_style)
* [text-decoration](#text_decoration)
* [color](#color)
* [opacity](#opacity)
* [background and background-*](#background_and_friends)
* [width](#width)
* [height](#height)
* [border](#border)
* [border-radius and border-*-radius](#border_radius_and_friends)

<h2 id=font_family>font-family</h2>
The font-family property specifies the font for an element. Separate fonts by comma or whitespace. If a font name contains white-space, it must be quoted.
Only first font will be tried to use. If font is not supported, "Book" font will be used.

Here are some examples:

	font-family: Calibri, sans-serif;
	font-family: "Arial Black" sans-serif;


<h2 id=font_size>font-size</h2>
Sets the size of a font. Currently pt and px is equal. Percentage sets size to zero. Will be fixed later.

Here are some examples:

	font-size: 14.0pt;
	font-size: 14px;
	font-size: 80%;

<h2 id=letter_spacing>letter-spacing</h2>
Increases or decreases the space between characters in a text.

Here are some examples:

	letter-spacing: 15px;
	letter-spacing: -5px;

<h2 id=font_background>font-background</h2>
Sets background of the text. See how to correctly set value of property [here](#color).

<h2 id=font_weight>font-weight</h2>
Sets how thick or thin characters in text should be displayed. Only integer values is supported.
If value < 600 font is normal. If value >= 600 font is bold.

Here are some examples:

	font-weight: 400;
	font-weight: 620;


<h2 id=font_style>font-style</h2>
Specifies the font style for a text. Only 'italic' and 'normal' styles supported.

Here are some examples:

	font-style: italic;
	font-style: normal;

<h2 id=text_decoration>text-decoration</h2>
Specifies the decoration added to text. Currently this property support only 'none' value.

Here is an example:

	text-decoration: none;

<h2 id=color>color</h2>
Specifies the color of text.
You can use any color name from lib\colorname.flow. Or the same names from here: https://xkcd.com/color/rgb/
Also you can set color in hex or integer value.

Here are some examples:

	color: blue;
	color: #aabbcc;
	color: 12345;

<h2 id=opacity>opacity</h2>
The opacity property sets the opacity level for an element.

Here is an example:

	opacity: 0.5;

<h2 id=background_and_friends>background and background-*</h2>
The background property sets all the background properties in one declaration.
The background-color property sets the background color of an element.
The background-image property sets one or more background images for an element.
linear-gradient is also supported. See examples for linear gradient [here](#border)
Currently you can set only a color of background. See how to correctly set color value of property [here](#color).
You can use url inside background property.

Here are some examples:

	background: url("images/close.png");
	background-image: url(images/close.png);
	background-color: blue;

<h2 id=width>width</h2>
Sets the width of an element. Currently pt and px is equal. Percentage sets size to zero. Will be fixed later.

Here are some examples:

	width: 14.0pt;
	width: 14px;
	width: 80%;

<h2 id=height>height</h2>
Sets the height of an element. Currently pt and px is equal. Percentage sets size to zero. Will be fixed later.

Here are some examples:

	height: 14.0pt;
	height: 14px;
	height: 80%;

<h2 id=border>border</h2>
Allow you to specify the style, size, and color of an element's border.
Currently only solid style is supported.
linear-gradient is also supported. Syntax for linear-gradient:

	linear-gradient(angle in degrees, color1, color2, any number of other colors);

Here are some examples (order of border-style, border-width and border-color is not important):

	border: solid 30px blue;
	border: solid;
	border: solid 30px;
	border: solid blue;
	border: solid #acb;
	border: linear-gradient(0deg, red, blue, green);

<h2 id=border_radius_and_friends>border-radius and border-*-radius</h2>
The border-radius property is a shorthand property for setting the four border-*-radius properties.
The border-*-radius property defines the shape of the border of the * corner.

Here are some examples:

	border-radius: 2em;
	border-radius: 2em 70px;
	border-radius: 2em 70px 1em;
	border-radius: 2em 70px 1em 1px;
	border-top-left-radius:2em;
	border-top-right-radius:2em;
	border-bottom-right-radius:2em;
	border-bottom-left-radius:2em;

<h2 id=selectors>Selectors and inherit</h2>

Before you will extend any class, or add a selector, you should define this css class first.

You may extend one class with another using syntax:

	parent_class {
		color:black;
		width:20px;
		height:15px;
	}

	class1 parent_class_name {
		color:red;
		width:inherit;
	}

class1 in this example will be equal to

	class1 {
		color:red;
		width:20px;
		height:15px;
	}

You may also set definition to multiply classes with one definition:

	class1, class2, class3 {...}

Parser can parse one type of selectors:

	class_name:selector_name

In Tropico currently we support this selectors:

	:pressed
	:hover
	:disabled

Supported syntax:

	.sample1
	{
		font-family: unreal sans-serif;
		font-size:48.0pt;
		font-background:blue;
		font-style:normal;
		text-decoration:none;
		color:grey;
		width:14;
		height:15;
		background:blue;
	}
	.sample1:pressed
	{
		font-background:red;
		background:red;
	}
	.sample1:hover
	{
		font-background:black;
		background:black;
	}
	.sample1:disabled
	{
		font-background:green;
		background:green;
	}
