Object subclass: #TopBar
	instanceVariableNames: 'world costs ends index count msText fpsText processCount procText lastUpdate fonts lastRemote lastTimeScale staticSegment sparkX procX fpsX msX statsY cachedWidth cachedPaper cachedInk cachedAccent cachedImageName cachedProcW cachedFpsW cachedMsW cachedHelp cachedRemote cachedTimeScale lastMsTenths lastFps lastProcCount sparkCosts sparkIndex sparkCount settledCount'
	classVariableNames: ''
	package: 'UI-Windows'!

TopBar comment: 'I am the menu bar at the top of the World (Blue Book: white, a 1-point rule): the brand (SamaltakIcon), the image name, the hint "Click the desktop for the World menu", at the right the ? button (World helpHandler) and the REMOTE tag once a remote session acted on the image (it flashes at each command), the SLOW tag while animations run slowed down (Animation timeScale), and the compositor''s statistics — a sparkline of the last 64 frame times (ms between presented frames, the 16.7 ms budget as a hairline: a stutter shows as a spike), the mean frame time of the last 32 frames, the frames presented in the last second and the number of Processes. The Compositor feeds me FrameRecords-worth of numbers (noteFrame:end:) and draws me every frame; the readout (texts and sparkline) is refreshed at most twice a second and only when its text or sparkline changed (updateAt:presenting:), so between refreshes it draws the same and damages nothing. It rides along with frames presented for something else: alone it makes one frame only, three seconds after the last frame it counted, to show the settled numbers (0 fps); so an idle World presents nothing, and one that presents now and then (a Process Browser) no more often.'!

!TopBar methodsFor: 'initialization'!
setWorld: aWorld
	world := aWorld.
	costs := Array new: 64 withAll: 0.
	ends := Array new: 64 withAll: 0.
	index := 0.
	count := 0.
	msText := '– ms'.
	fpsText := '– fps'.
	processCount := 0.
	procText := ''.
	lastUpdate := 0
! !

!TopBar methodsFor: 'accessing'!
height
	"26 points and the rule; none in a World without a top bar (an AppWorld)."
	^world showsTopBar ifTrue: [27] ifFalse: [0]
!
processCount
	^processCount
!
statsText
	^msText, ' ', fpsText, ' | ', procText
!
font: aSymbol
	| f |
	fonts isNil ifTrue: [fonts := IdentityDictionary new].
	(f := fonts atOrNil: aSymbol) isNil ifFalse: [^f].
	^fonts at: aSymbol put: (aSymbol == #mono
		ifTrue: [Font faceNamed: 'JetBrainsMono-Regular' size: 11]
		ifFalse: [aSymbol == #monoBold
			ifTrue: [Font faceNamed: 'JetBrainsMono-Bold' size: 11]
			ifFalse: [aSymbol == #brand
				ifTrue: [Font faceNamed: 'IosevkaEtoile-Italic' size: 14]
				ifFalse: [aSymbol == #italic
					ifTrue: [Font faceNamed: 'IosevkaEtoile-Italic' size: 13]
					ifFalse: [Font faceNamed: 'IosevkaEtoile-Regular' size: 13]]]])
!
resetFonts
	fonts := nil.
	staticSegment := nil
! !

!TopBar methodsFor: 'statistics'!
noteFrame: costMicros end: endMicros
	"A frame was presented at endMicros: note the frame time (ms since the previous frame; costMicros is the compositor's work for it). The microsecond clock starts again with the image (a resumed snapshot, a rebuilt VM): the frames before are forgotten."
	| previous |
	(count > 0 and: [endMicros < (ends at: index)]) ifTrue: [self forgetFrames].
	previous := count = 0 ifTrue: [endMicros - costMicros] ifFalse: [ends at: index].
	index := index \\ 64 + 1.
	costs at: index put: (endMicros - previous min: 1000000) / 1000.0.
	ends at: index put: endMicros.
	count := count + 1
!
processCount: anInteger
	processCount := anInteger
!
forgetFrames
	costs := Array new: 64 withAll: 0.
	ends := Array new: 64 withAll: 0.
	index := 0.
	count := 0.
	lastUpdate := 0.
	lastMsTenths := nil.
	lastFps := nil.
	lastProcCount := nil.
	sparkCosts := costs copy.
	sparkIndex := sparkCount := 0
!
updateAt: nowMicros
	^self updateAt: nowMicros presenting: true
!
updateAt: nowMicros presenting: aBoolean
	"Refresh the texts at most twice a second; answer whether what I draw changed. The tags change at once. With aBoolean false (no other reason for a frame) only once after the frames stopped: three seconds after the last counted one, when the numbers have settled."
	| n sum fps recent remote scale msTenths changed |
	remote := self remoteSince: nowMicros // 1000.
	scale := Animation timeScale.
	(remote = lastRemote and: [scale = lastTimeScale]) ifFalse: [
		lastRemote := remote.
		lastTimeScale := scale.
		^world showsTopBar].
	aBoolean
		ifTrue: [nowMicros - lastUpdate < 500000 ifTrue: [^false]]
		ifFalse: [
			(count > 0 and: [settledCount ~= count and: [nowMicros - (ends at: index) > 3000000]]) ifFalse: [^false].
			settledCount := count].
	lastUpdate := nowMicros.
	n := count min: 32.
	sum := 0.
	0 to: n - 1 do: [:i | sum := sum + (costs at: (index - i - 1) \\ 64 + 1)].
	recent := 0.
	1 to: ends size do: [:i | | e |
		e := ends at: i.
		(e > 0 and: [nowMicros - e <= 1000000]) ifTrue: [recent := recent + 1]].
	fps := recent.
	msTenths := n = 0 ifTrue: [-1] ifFalse: [(sum / n * 10.0) rounded].
	changed := false.
	msTenths = lastMsTenths ifFalse: [
		lastMsTenths := msTenths.
		msText := n = 0 ifTrue: ['– ms'] ifFalse: [((sum / n) printShowingDecimalPlaces: 1), ' ms'].
		changed := true].
	fps = lastFps ifFalse: [
		lastFps := fps.
		fpsText := fps printString, ' fps'.
		changed := true].
	processCount = lastProcCount ifFalse: [
		lastProcCount := processCount.
		procText := processCount printString, ' processes'.
		changed := true].
	(changed not and: [sparkCount = count]) ifTrue: [^false].
	"the spark line drawn is the one of these texts"
	(sparkCosts isNil or: [sparkCosts size ~= costs size])
		ifTrue: [sparkCosts := costs copy]
		ifFalse: [sparkCosts replaceFrom: 1 to: costs size with: costs startingAt: 1].
	sparkIndex := index.
	sparkCount := count.
	^world showsTopBar
! !

!TopBar methodsFor: 'drawing'!
drawOn: c
	"The brand and, at the right, ? and the tags always; the rest while it fits, in the order of importance: the process count, the image name, fps, ms, the sparkline, its label, the hint (the first to go when the World is narrow)."
	| w paper ink accent imageName help remote timeScale mono monoBold procW fpsW msW |
	world showsTopBar ifFalse: [^self].
	w := world extent x.
	paper := Color named: #panel.
	ink := Color ink.
	accent := Color ultramarine.
	imageName := world imageName.
	help := World helpHandler notNil.
	remote := self remoteSince: Time millisecondClockValue.
	timeScale := Animation timeScale.
	mono := self font: #mono.
	monoBold := self font: #monoBold.
	procW := mono widthOf: procText.
	fpsW := mono widthOf: fpsText.
	msW := monoBold widthOf: msText.
	(staticSegment notNil
		and: [cachedWidth = w
		and: [cachedPaper = paper
		and: [cachedInk == ink
		and: [cachedAccent == accent
		and: [cachedImageName = imageName
		and: [cachedProcW = procW
		and: [cachedFpsW = fpsW
		and: [cachedMsW = msW
		and: [cachedHelp == help
		and: [cachedRemote = remote
		and: [cachedTimeScale = timeScale
		and: [c replay: staticSegment]]]]]]]]]]]])
		ifFalse: [
			staticSegment := c record: [
				self drawStaticOn: c width: w imageName: imageName help: help remote: remote timeScale: timeScale
					procW: procW fpsW: fpsW msW: msW].
			cachedWidth := w.
			cachedPaper := paper.
			cachedInk := ink.
			cachedAccent := accent.
			cachedImageName := imageName.
			cachedProcW := procW.
			cachedFpsW := fpsW.
			cachedMsW := msW.
			cachedHelp := help.
			cachedRemote := remote.
			cachedTimeScale := timeScale].
	procX isNil ifFalse: [c drawString: procText atX: procX y: statsY font: mono color: ink].
	fpsX isNil ifFalse: [c drawString: fpsText atX: fpsX y: statsY font: mono color: ink].
	msX isNil ifFalse: [c drawString: msText atX: msX y: statsY font: monoBold color: ink].
	sparkX isNil ifFalse: [self drawSparkOn: c x: sparkX y: 5]
!
drawStaticOn: c width: w imageName: imageName help: help remote: remote timeScale: timeScale procW: procW fpsW: fpsW msW: msW
	| x font label hint keep pieces avail |
	c fillRect: (0 @ 0 extent: w @ 26) color: (Color named: #panel).
	c fillRect: (0 @ 26 extent: w @ 1) color: ((Color named: #panel) = Color paper ifTrue: [Color ink] ifFalse: [Color named: #ink3]).
	c image: (SamaltakIcon formSide: (20 * c scale) ceiling) in: (12 @ 3 extent: 20 @ 20).
	font := self font: #brand.
	c drawString: 'Samaltak' at: 37 @ (26 - font lineHeight / 2) rounded font: font color: Color ink.
	c drawString: 'Samaltak' at: 37.5 @ (26 - font lineHeight / 2) rounded font: font color: Color ink.
	x := 37 + (font widthOf: 'Samaltak') + 14.
	font := self font: #regular.
	label := Font header.
	hint := 'Click the desktop for the World menu'.
	avail := w - 12 - self fixedRightWidth - x.
	pieces := OrderedCollection new.
	pieces
		add: #procs -> (procW + 8);
		add: #name -> (15 + (font widthOf: imageName) + 14);
		add: #fps -> (7 + fpsW);
		add: #ms -> (7 + msW);
		add: #spark -> (7 + 64);
		add: #label -> (7 + (label widthOf: 'compositor')).
	pieces add: #hint -> (((self font: #italic) widthOf: hint) + 14).
	keep := IdentitySet new.
	pieces do: [:p |
		p value > avail ifTrue: [^self drawOn: c keeping: keep from: x font: font hint: hint imageName: imageName help: help remote: remote timeScale: timeScale procW: procW fpsW: fpsW msW: msW].
		avail := avail - p value.
		keep add: p key].
	self drawOn: c keeping: keep from: x font: font hint: hint imageName: imageName help: help remote: remote timeScale: timeScale procW: procW fpsW: fpsW msW: msW
!
drawOn: c keeping: keep from: left font: font hint: hint imageName: imageName help: help remote: remote timeScale: timeScale procW: procW fpsW: fpsW msW: msW
	| mono label x hintLeft right |
	mono := self font: #mono.
	label := Font header.
	x := left.
	hintLeft := x.
	sparkX := nil.
	procX := nil.
	fpsX := nil.
	msX := nil.
	(keep includes: #name) ifTrue: [
		c fillRect: (x @ 7 extent: 1 @ 13) color: Color ink.
		x := x + 15.
		c drawString: imageName at: x @ (26 - font lineHeight / 2) rounded font: font color: Color ink.
		hintLeft := x + (font widthOf: imageName) + 14].
	"right to left"
	statsY := (26 - mono lineHeight / 2) rounded.
	right := world extent x - 12.
	help ifTrue: [
		right := self drawHelpOn: c right: right.
		right := right - 8].
	remote ifNotNil: [:flash |
		right := self drawRemoteTagOn: c right: right flash: flash.
		right := right - 10].
	timeScale = 1 ifFalse: [
		right := self drawSlowTagOn: c right: right.
		right := right - 10].
	(keep includes: #procs) ifTrue: [
		right := right - procW.
		procX := right.
		right := right - 8].
	(keep includes: #fps) ifTrue: [
		c fillRect: (right @ 7 extent: 1 @ 13) color: Color ink.
		right := right - 7 - fpsW.
		fpsX := right].
	(keep includes: #ms) ifTrue: [
		right := right - 7 - msW.
		msX := right].
	(keep includes: #spark) ifTrue: [
		right := right - 7 - 64.
		sparkX := right].
	(keep includes: #label) ifTrue: [
		right := right - 7 - (label widthOf: 'compositor').
		c drawString: 'compositor' at: right @ (26 - label lineHeight / 2) rounded font: label color: Color ink].
	(keep includes: #hint) ifTrue: [
		c drawString: hint
			in: (hintLeft @ 0 corner: (right - 14) @ 26) font: (self font: #italic) color: (Color named: #ink3) align: #center]
!
fixedRightWidth
	"What ? and the tags take at the right, as drawOn:keeping:... places them."
	| width |
	width := 0.
	World helpHandler notNil ifTrue: [width := width + 20 + 8].
	(self remoteSince: Time millisecondClockValue) notNil ifTrue: [width := width + self remoteTagWidth + 10].
	Animation timeScale = 1 ifFalse: [width := width + self slowTagWidth + 10].
	^width
!
drawSparkOn: c in: r
	self drawSparkOn: c x: r left y: r top
!
drawSparkOn: c x: rx y: ry
	"0 … 33.4 ms (two frame budgets) bottom to top; a frame over 20 ms (a missed vsync) gets a dot"
	| n rightEdge baseY prevX prevY color age |
	sparkCosts isNil ifTrue: [^self].
	n := sparkCount min: 64.
	n < 2 ifTrue: [^self].
	rightEdge := rx + 64.
	baseY := ry + 15.0.
	color := Color ultramarine.
	prevX := nil.
	prevY := nil.
	age := n - 1.
	[age >= 0] whileTrue: [ | v px py |
		v := sparkCosts at: (sparkIndex - age - 1) \\ 64 + 1.
		px := rightEdge - age.
		py := baseY - ((v min: 33.4) / 33.4 * 14.0).
		prevX isNil ifFalse: [c lineX0: prevX y0: prevY x1: px y1: py color: color width: 1].
		v > 20 ifTrue: [c fillLeft: px - 1.5 top: py - 1.5 right: px + 1.5 bottom: py + 1.5 color: color].
		prevX := px.
		prevY := py.
		age := age - 1]
! !

!TopBar methodsFor: 'remote tag'!
remoteSince: nowMs
	"nil while no remote session acted on the image; else whether its last command is less than 220 ms old (the tag flashes)."
	| last |
	last := RemoteControl lastRequestTime.
	last isNil ifTrue: [^nil].
	^nowMs - last < 220
!
drawRemoteTagOn: c right: right flash: aBoolean
	"The prototype's REMOTE tag: a small ultramarine-framed caps label with a dot; inverted while it flashes."
	| font label w r ink |
	font := Font header.
	label := 'REMOTE'.
	w := self remoteTagWidth.
	r := (right - w) @ 4 extent: w @ 18.
	ink := aBoolean ifTrue: [Color paper] ifFalse: [Color ultramarine].
	aBoolean ifTrue: [c fillRect: r color: Color ultramarine].
	c strokeRect: r color: Color ultramarine width: 1.
	c fillRect: ((r left + 6) @ (r top + 6) extent: 6 @ 6) color: ink.
	c drawString: label at: (r left + 17) @ (r top + (18 - font lineHeight / 2) rounded) font: font color: ink.
	^r left
!
drawSlowTagOn: c right: right
	"While animations run slowed down: an ultramarine tag with the factor, e.g. 10× SLOW."
	| font label w r |
	font := Font header.
	label := self slowTagLabel.
	w := self slowTagWidth.
	r := (right - w) @ 4 extent: w @ 18.
	c fillRect: r color: Color ultramarine.
	c drawString: label at: (r left + 6) @ (r top + (18 - font lineHeight / 2) rounded) font: font color: Color paper.
	^r left
!
remoteTagWidth
	^6 + 6 + 5 + (Font header widthOf: 'REMOTE') + 6
!
slowTagLabel
	^Animation timeScale printString, '× SLOW'
!
slowTagWidth
	^6 + (Font header widthOf: self slowTagLabel) + 6
!
drawHelpOn: c right: right
	"The ? button (opens Help, like the World menu's Help…)."
	| r font |
	font := self font: #regular.
	r := (right - 20) @ 3 extent: 20 @ 20.
	c drawString: '?' in: r font: font color: Color ink align: #center.
	^r left
!
helpRect
	^(world extent x - 32) @ 3 extent: 20 @ 20
! !

!TopBar methodsFor: 'remote control'!
remoteRole
	^#topbar
!
remoteLabel
	^world imageName
!
remoteName
	^'top'
!
remoteState
	^Array with: 'compositor="', msText, ' ', fpsText, '"' with: 'processes=', processCount printString
!
remoteBounds
	^0 @ 0 extent: world extent x @ 26
!
remoteChildren
	^#()
! !

!TopBar class methodsFor: 'instance creation'!
world: aWorld
	^self new setWorld: aWorld
! !
