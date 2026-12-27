import SwiftUI

private enum AppearancePopoverTab: String, CaseIterable, Identifiable {
    case typography = "Typography"
    case highlight = "Highlight"

    var id: String { rawValue }
}

struct ReaderAppearancePopover: View {
    @Binding var appearance: EPUBReaderAppearance
    var showPublisherToggle: Bool = true
    var highlightStore: HighlightAppearanceStore? = nil
    @State private var selectedTab: AppearancePopoverTab = .typography

    init(
        appearance: Binding<EPUBReaderAppearance>,
        showPublisherToggle: Bool = true,
        highlightStore: HighlightAppearanceStore? = nil,
        initialTab: Int = 0
    ) {
        self._appearance = appearance
        self.showPublisherToggle = showPublisherToggle
        self.highlightStore = highlightStore
        self._selectedTab = State(initialValue: initialTab == 1 ? .highlight : .typography)
    }

    var body: some View {
        VStack(spacing: MoonReaderSpacing.sm) {
            if highlightStore != nil {
                Picker("Section", selection: $selectedTab) {
                    ForEach(AppearancePopoverTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, MoonReaderSpacing.lg)
                .padding(.top, MoonReaderSpacing.md)
            }

            ScrollView {
                if selectedTab == .highlight, let highlightStore {
                    HighlightAppearanceEditor(
                        store: highlightStore,
                        theme: appearance.theme
                    )
                    .padding(MoonReaderSpacing.lg)
                } else {
                    typographyBody
                        .padding(MoonReaderSpacing.lg)
                }
            }
            .frame(maxHeight: 500)
        }
        .frame(width: 332)
    }

    private var typographyBody: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.md) {
            VStack(alignment: .leading, spacing: MoonReaderSpacing.xs) {
                Text("Theme")
                    .font(MoonReaderTypography.sectionHeader)
                    .foregroundStyle(.secondary)
                HStack(spacing: MoonReaderSpacing.sm) {
                    ForEach(EPUBReaderTheme.allCases) { theme in
                        Button {
                            appearance.theme = theme
                        } label: {
                            VStack(spacing: 4) {
                                Circle()
                                    .fill(theme.swatchColor)
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        Text("A")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(theme.inkPreviewColor)
                                    )
                                    .overlay(
                                        Circle().stroke(
                                            appearance.theme == theme ? Color.accentColor : MoonReaderColors.hairlineBorder,
                                            lineWidth: appearance.theme == theme ? 2.5 : 1
                                        )
                                    )
                                Text(theme.rawValue)
                                    .font(.caption2)
                                    .foregroundStyle(appearance.theme == theme ? Color.accentColor : .secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(theme.rawValue) theme")
                    }
                }
            }

            Divider()

            HStack {
                Text("Text Size")
                    .font(.subheadline)
                Spacer()
                Button {
                    appearance.fontScale = max(80, appearance.fontScale - 10)
                } label: {
                    Image(systemName: "textformat.size.smaller")
                }
                .disabled(appearance.fontScale <= 80)
                .accessibilityLabel("Decrease text size")

                Text("\(appearance.fontScale)%")
                    .font(MoonReaderTypography.numericCaption)
                    .frame(width: 44)

                Button {
                    appearance.fontScale = min(200, appearance.fontScale + 10)
                } label: {
                    Image(systemName: "textformat.size.larger")
                }
                .disabled(appearance.fontScale >= 200)
                .accessibilityLabel("Increase text size")
            }

            HStack {
                Text("Font")
                    .font(.subheadline)
                Spacer()
                Picker("Font", selection: $appearance.fontFamily) {
                    ForEach(EPUBFontFamily.allCases) { family in
                        Text(family.rawValue).tag(family)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
            }
            .disabled(showPublisherToggle && appearance.usePublisherFormatting)

            HStack {
                Text("Alignment")
                    .font(.subheadline)
                Spacer()
                Picker("Alignment", selection: $appearance.textAlignment) {
                    ForEach(EPUBTextAlignment.allCases) { align in
                        Text(align.rawValue).tag(align)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
            }
            .disabled(showPublisherToggle && appearance.usePublisherFormatting)

            if !appearance.layoutMode.isPaged {
                HStack {
                    Text("Measure")
                        .font(.subheadline)
                    Spacer()
                    Picker("Measure", selection: $appearance.pageWidth) {
                        ForEach(EPUBPageWidth.allCases) { width in
                            Text(width.rawValue).tag(width)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Line Spacing")
                    Spacer()
                    Text(String(format: "%.2f", appearance.lineSpacing))
                        .font(MoonReaderTypography.numericCaption)
                        .foregroundStyle(.secondary)
                }
                Slider(value: $appearance.lineSpacing, in: 1.2...2.2, step: 0.05)
                    .disabled(showPublisherToggle && appearance.usePublisherFormatting)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Paragraph Spacing")
                    Spacer()
                    Text(String(format: "%.2f em", appearance.paragraphSpacingEm))
                        .font(MoonReaderTypography.numericCaption)
                        .foregroundStyle(.secondary)
                }
                Slider(value: $appearance.paragraphSpacingEm, in: 0.35...1.60, step: 0.05)
                    .disabled(showPublisherToggle && appearance.usePublisherFormatting)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Brightness")
                    Spacer()
                    Text("\(Int((appearance.brightness * 100).rounded()))%")
                        .font(MoonReaderTypography.numericCaption)
                        .foregroundStyle(.secondary)
                }
                Slider(value: $appearance.brightness, in: 0.55...1.0, step: 0.05)
            }

            if showPublisherToggle {
                Divider()
                Toggle("Restore Publisher Formatting", isOn: $appearance.usePublisherFormatting)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.subheadline)
            }
        }
    }
}

struct HighlightAppearanceEditor: View {
    @ObservedObject var store: HighlightAppearanceStore
    let theme: EPUBReaderTheme

    @State private var hexInput: String = ""
    @State private var hexValidationError: String?
    @State private var pickedColor: Color = HighlightPreset.softAmber.fallbackColor
    @State private var customForegroundColor: Color = .white

    private var active: HighlightAppearance {
        store.activeAppearance
    }

    private var themeColors: (background: String, foreground: String, link: String) {
        theme.colors
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.md) {
            if store.bookID != nil {
                Toggle("Customize for this book only", isOn: Binding(
                    get: { store.isUsingBookOverride },
                    set: { enabled in
                        store.setBookOverrideEnabled(enabled)
                        syncInputsFromStore()
                    }
                ))
                .font(.subheadline)
            }

            previewBox

            VStack(alignment: .leading, spacing: MoonReaderSpacing.xs) {
                Text("Dark-Theme Presets")
                    .font(MoonReaderTypography.sectionHeader)
                    .foregroundStyle(.secondary)
                HStack(spacing: MoonReaderSpacing.sm) {
                    ForEach(HighlightPreset.allPresets) { preset in
                        let selected = active.selectedPresetID == preset.id
                        Button {
                            var updated = active
                            updated.selectPreset(preset)
                            apply(updated)
                            syncInputsFromStore()
                        } label: {
                            Circle()
                                .fill(preset.fallbackColor)
                                .frame(width: 26, height: 26)
                                .overlay(
                                    Circle().stroke(
                                        selected ? Color.white : MoonReaderColors.hairlineBorder,
                                        lineWidth: selected ? 2.5 : 1
                                    )
                                )
                                .overlay(
                                    Circle().stroke(
                                        selected ? Color.accentColor : Color.clear,
                                        lineWidth: 1.5
                                    )
                                    .padding(-2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("\(preset.name) (\(preset.hex))")
                        .accessibilityLabel("\(preset.name) highlight preset")
                    }
                }
            }

            HStack(spacing: MoonReaderSpacing.sm) {
                ColorPicker("Highlight Color", selection: $pickedColor, supportsOpacity: true)
                    .onChange(of: pickedColor) { newColor in
                        if let rgba = rgbaFromSwiftUIColor(newColor) {
                            var updated = active
                            updated.highlightHex = rgba.hex6
                            updated.selectedPresetID = nil
                            if rgba.a < 0.999 {
                                updated.opacity = max(0.15, rgba.a)
                            }
                            apply(updated)
                            hexInput = updated.highlightHex
                            hexValidationError = nil
                        }
                    }

                Spacer()

                TextField("#6B5428", text: $hexInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 108)
                    .onChange(of: hexInput) { value in
                        validateAndApplyHex(value)
                    }
            }

            if let hexValidationError {
                Text(hexValidationError)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Highlight Opacity")
                    Spacer()
                    Text("\(Int((active.opacity * 100).rounded()))%")
                        .font(MoonReaderTypography.numericCaption)
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { active.opacity },
                        set: { newOpacity in
                            var updated = active
                            updated.opacity = newOpacity
                            apply(updated)
                        }
                    ),
                    in: 0.15...1.0,
                    step: 0.05
                )
            }

            Picker(
                "Text Contrast",
                selection: Binding(
                    get: { active.foregroundMode },
                    set: { mode in
                        var updated = active
                        updated.foregroundMode = mode
                        apply(updated)
                    }
                )
            ) {
                ForEach(HighlightForegroundMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if active.foregroundMode == .custom {
                ColorPicker("Text Color", selection: $customForegroundColor, supportsOpacity: false)
                    .onChange(of: customForegroundColor) { color in
                        if let rgba = rgbaFromSwiftUIColor(color) {
                            var updated = active
                            updated.customForegroundHex = rgba.hex6
                            apply(updated)
                        }
                    }
            }

            Toggle(
                "Clear highlight when speech stops",
                isOn: Binding(
                    get: { active.clearHighlightOnStop },
                    set: { val in
                        var updated = active
                        updated.clearHighlightOnStop = val
                        apply(updated)
                    }
                )
            )
            .font(.caption)

            HStack {
                if store.isUsingBookOverride {
                    Button("Use Global Default") {
                        store.resetBookOverrideToGlobal()
                        syncInputsFromStore()
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button("Reset to Default") {
                    var updated = HighlightAppearance.default
                    updated.clearHighlightOnStop = active.clearHighlightOnStop
                    if store.isUsingBookOverride {
                        store.updateForCurrentBook(updated)
                    } else {
                        store.resetGlobalToDefault()
                    }
                    syncInputsFromStore()
                }
                .controlSize(.small)
            }
        }
        .onAppear(perform: syncInputsFromStore)
    }

    private var previewBox: some View {
        let bgRGBA = active.highlightRGBA
        let fgRGBA = active.resolvedForegroundRGBA(themeBackgroundHex: themeColors.background)
        var prefix = AttributedString("The lantern glowed across the harbor. ")
        prefix.foregroundColor = theme.inkPreviewColor
        var spoken = AttributedString("Her footsteps echoed softly down the stone pier.")
        spoken.backgroundColor = bgRGBA.swiftUIColor.opacity(active.effectiveAlpha)
        spoken.foregroundColor = fgRGBA.swiftUIColor
        return VStack(alignment: .leading, spacing: 6) {
            Text(prefix + spoken)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MoonReaderSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.swatchColor)
        .clipShape(RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall))
        .overlay(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                .stroke(MoonReaderColors.hairlineBorder, lineWidth: 1)
        )
    }

    private func apply(_ updated: HighlightAppearance) {
        if store.isUsingBookOverride {
            store.updateForCurrentBook(updated)
        } else {
            store.updateGlobal(updated)
        }
    }

    private func syncInputsFromStore() {
        hexInput = active.highlightHex
        hexValidationError = nil
        pickedColor = active.highlightRGBA.swiftUIColor
        if case .valid(_, let fg) = HighlightHexValidator.validate(active.customForegroundHex) {
            customForegroundColor = fg.swiftUIColor
        }
    }

    private func validateAndApplyHex(_ value: String) {
        switch HighlightHexValidator.validate(value) {
        case .valid(let normalized, let rgba):
            hexValidationError = nil
            var updated = active
            updated.highlightHex = normalized
            updated.selectedPresetID = HighlightPreset.allPresets.first(where: { $0.hex == normalized })?.id
            if normalized.count == 9 {
                updated.opacity = max(0.15, rgba.a)
            }
            apply(updated)
            pickedColor = rgba.swiftUIColor
        case .invalid(let reason):
            hexValidationError = reason
        }
    }

    private func rgbaFromSwiftUIColor(_ color: Color) -> RGBAColor? {
        guard let cg = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return RGBAColor(
            r: Double(cg.redComponent),
            g: Double(cg.greenComponent),
            b: Double(cg.blueComponent),
            a: Double(cg.alphaComponent)
        )
    }
}

private extension HighlightPreset {
    var fallbackColor: Color {
        if case .valid(_, let rgba) = HighlightHexValidator.validate(hex) {
            return rgba.swiftUIColor
        }
        return Color(red: 0.42, green: 0.33, blue: 0.16)
    }
}
