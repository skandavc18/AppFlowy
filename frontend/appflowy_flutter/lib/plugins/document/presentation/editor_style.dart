import 'dart:io';
import 'dart:ui' as ui;

import 'package:appflowy/generated/locale_keys.g.dart';
import 'package:appflowy/mobile/application/page_style/document_page_style_bloc.dart';
import 'package:appflowy/plugins/document/application/document_appearance_cubit.dart';
import 'package:appflowy/plugins/document/presentation/editor_plugins/base/font_colors.dart';
import 'package:appflowy/plugins/document/presentation/editor_plugins/find_and_replace/document_search_highlight.dart';
import 'package:appflowy/plugins/document/presentation/editor_plugins/plugins.dart';
import 'package:appflowy/plugins/document/presentation/editor_plugins/spell_check/spell_check_decoration.dart';
import 'package:appflowy/plugins/inline_actions/inline_actions_menu.dart';
import 'package:appflowy/shared/google_fonts_extension.dart';
import 'package:appflowy/shared/editor_surface_style.dart';
import 'package:appflowy/shared/paper_theme.dart';
import 'package:appflowy/shared/object_type_typography.dart';
import 'package:appflowy/shared/text_rendering.dart';
import 'package:appflowy/shared/workspace_layout.dart';
import 'package:appflowy/util/font_family_extension.dart';
import 'package:appflowy/util/string_extension.dart';
import 'package:appflowy/util/theme_extension.dart';
import 'package:appflowy/workspace/application/appearance_defaults.dart';
import 'package:appflowy/workspace/application/settings/appearance/appearance_cubit.dart';
import 'package:appflowy/workspace/application/settings/appearance/base_appearance.dart';
import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor_plugins/appflowy_editor_plugins.dart';
import 'package:collection/collection.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flowy_infra/theme_extension.dart';
import 'package:flowy_infra_ui/style_widget/font_weight.dart';
import 'package:flowy_infra_ui/style_widget/hover.dart';
import 'package:flowy_infra_ui/widget/flowy_tooltip.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:universal_platform/universal_platform.dart';

import 'editor_plugins/desktop_toolbar/link/link_hover_menu.dart';
import 'editor_plugins/toolbar_item/more_option_toolbar_item.dart';

class EditorStyleCustomizer {
  EditorStyleCustomizer({
    required this.context,
    required this.padding,
    this.width,
    this.editorState,
  });

  /// Main-page layout is derived from this pane, not a previous render box or
  /// the physical window. Other editor hosts retain their explicit padding.
  factory EditorStyleCustomizer.document({
    required BuildContext context,
    required BoxConstraints constraints,
    required double preferredMaxWidth,
    EditorState? editorState,
    ui.TextDirection textDirection = ui.TextDirection.ltr,
  }) {
    final geometry = WorkspaceDocumentGeometry.resolve(
      availableWidth: WorkspaceLayout.availableWidth(
        constraints,
        fallbackWidth: preferredMaxWidth,
      ),
      preferredMaxWidth: preferredMaxWidth,
      actionGutterWidth: BlockActionList.gutterWidth,
    );
    return EditorStyleCustomizer(
      context: context,
      padding: geometry.editorPaddingFor(textDirection),
      width: geometry.pageWidth,
      editorState: editorState,
    );
  }

  /// Page headers do not have an action row. Reserve exactly the space the
  /// body row uses, on its leading side only, so their reading edges coincide.
  static EdgeInsets documentHeaderPadding(
    EdgeInsets editorPadding, {
    ui.TextDirection textDirection = ui.TextDirection.ltr,
  }) =>
      editorPadding +
      (textDirection == ui.TextDirection.rtl
          ? const EdgeInsets.only(right: BlockActionList.gutterWidth)
          : const EdgeInsets.only(left: BlockActionList.gutterWidth));

  final BuildContext context;
  final EdgeInsets padding;
  final double? width;
  final EditorState? editorState;

  static const double maxDocumentWidth = 480 * 4;
  static const double minDocumentWidth = 480;

  static EdgeInsets get documentPadding => UniversalPlatform.isMobile
      ? EdgeInsets.zero
      : EdgeInsets.only(
          left: 40,
          right: 40 + EditorStyleCustomizer.optionMenuWidth,
        );

  static double get nodeHorizontalPadding =>
      UniversalPlatform.isMobile ? 24 : 0;

  static EdgeInsets get documentPaddingWithOptionMenu =>
      documentPadding + EdgeInsets.only(left: optionMenuWidth);

  static double get optionMenuWidth => UniversalPlatform.isMobile ? 0 : 44;

  static Color? toolbarHoverColor(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark
        ? Theme.of(context).colorScheme.secondary
        : AFThemeExtension.of(context).toolbarHoverColor;
  }

  EditorStyle style() {
    if (UniversalPlatform.isDesktopOrWeb) {
      return desktop();
    } else if (UniversalPlatform.isMobile) {
      return mobile();
    }
    throw UnimplementedError();
  }

  EditorStyle desktop() {
    final theme = Theme.of(context);
    final afThemeExtension = AFThemeExtension.of(context);
    final appearanceFont = context.read<AppearanceSettingsCubit>().state.font;
    final appearance = context.read<DocumentAppearanceCubit>().state;
    final fontSize = appearance.fontSize;
    String fontFamily = appearance.fontFamily;
    if (fontFamily.isEmpty && appearanceFont.isNotEmpty) {
      fontFamily = appearanceFont;
    }

    final cursorColor = (editorState?.editable ?? true)
        ? (appearance.cursorColor ??
            DefaultAppearanceSettings.getDefaultCursorColor(context))
        : Colors.transparent;
    final baseStyle = baseTextStyle(fontFamily, fontSize: fontSize);
    final textStyle = _enhanceEditorTextStyle(
      baseStyle,
      fallbackColor: afThemeExtension.onBackground,
    );

    return EditorStyle.desktop(
      padding: padding,
      maxWidth: width,
      cursorColor: cursorColor,
      selectionColor: appearance.selectionColor ??
          DefaultAppearanceSettings.getDefaultSelectionColor(context),
      defaultTextDirection: appearance.defaultTextDirection,
      textStyleConfiguration: TextStyleConfiguration(
        lineHeight: ObjectTypeTypography.editorLineHeight,
        // on Windows, if applyHeightToFirstAscent is true, the first line will be too high.
        // it will cause the first line not aligned with the prefix icon.
        applyHeightToFirstAscent: UniversalPlatform.isWindows ? false : true,
        applyHeightToLastDescent: true,
        text: textStyle,
        bold: _enhanceEditorTextStyle(
          baseTextStyle(
            fontFamily,
            fontWeight: FontWeight.w700,
            fontSize: fontSize,
          ),
          fallbackColor: afThemeExtension.onBackground,
        ),
        italic: textStyle.copyWith(fontStyle: FontStyle.italic),
        underline: textStyle.copyWith(
          decoration: TextDecoration.underline,
        ),
        strikethrough: textStyle.copyWith(
          decoration: TextDecoration.lineThrough,
        ),
        href: textStyle.copyWith(
          color: theme.colorScheme.primary,
          decoration: TextDecoration.underline,
        ),
        code: GoogleFonts.robotoMono(
          textStyle: baseStyle.copyWith(
            fontWeight: FontWeight.normal,
            fontVariations: flowyFontVariationsForWeight(FontWeight.normal),
            color: EditorSurfaceStyle.inlineCodeForeground(context),
            backgroundColor: EditorSurfaceStyle.inlineCodeBackground(context),
          ),
        ),
      ),
      textSpanDecorator: customizeAttributeDecorator,
      textScaleFactor:
          context.watch<AppearanceSettingsCubit>().state.textScaleFactor,
      textSpanOverlayBuilder: _buildTextSpanOverlay,
    );
  }

  EditorStyle mobile() {
    final afThemeExtension = AFThemeExtension.of(context);
    final pageStyle = context.read<DocumentPageStyleBloc>().state;
    final theme = Theme.of(context);
    final fontSize = pageStyle.fontLayout.fontSize;
    final lineHeight = pageStyle.lineHeightLayout.lineHeight;
    final fontFamily = pageStyle.fontFamily ??
        context.read<AppearanceSettingsCubit>().state.font;
    final defaultTextDirection =
        context.read<DocumentAppearanceCubit>().state.defaultTextDirection;
    final textScaleFactor =
        context.read<AppearanceSettingsCubit>().state.textScaleFactor;
    final baseStyle = baseTextStyle(
      fontFamily,
      fontSize: fontSize,
    );
    final textStyle = _enhanceEditorTextStyle(
      baseStyle,
      fallbackColor: afThemeExtension.onBackground,
    );

    return EditorStyle.mobile(
      padding: padding,
      showBlockActionsOnSelection: UniversalPlatform.isAndroid,
      defaultTextDirection: defaultTextDirection,
      textStyleConfiguration: TextStyleConfiguration(
        lineHeight: lineHeight,
        text: textStyle,
        bold: _enhanceEditorTextStyle(
          baseTextStyle(
            fontFamily,
            fontWeight: FontWeight.w700,
            fontSize: fontSize,
          ),
          fallbackColor: afThemeExtension.onBackground,
        ),
        italic: textStyle.copyWith(fontStyle: FontStyle.italic),
        underline: textStyle.copyWith(decoration: TextDecoration.underline),
        strikethrough: textStyle.copyWith(
          decoration: TextDecoration.lineThrough,
        ),
        href: textStyle.copyWith(
          color: theme.colorScheme.primary,
          decoration: TextDecoration.underline,
        ),
        code: GoogleFonts.robotoMono(
          textStyle: baseStyle.copyWith(
            fontSize: fontSize,
            fontWeight: FontWeight.normal,
            fontVariations: flowyFontVariationsForWeight(FontWeight.normal),
            color: EditorSurfaceStyle.inlineCodeForeground(context),
            backgroundColor: EditorSurfaceStyle.inlineCodeBackground(context),
          ),
        ),
        applyHeightToFirstAscent: true,
        applyHeightToLastDescent: true,
      ),
      textSpanDecorator: customizeAttributeDecorator,
      magnifierSize: const Size(144, 96),
      textScaleFactor: textScaleFactor,
      mobileDragHandleLeftExtend: 12.0,
      mobileDragHandleWidthExtend: 24.0,
      textSpanOverlayBuilder: _buildTextSpanOverlay,
    );
  }

  TextStyle headingStyleBuilder(int level) {
    final String? fontFamily;
    final List<double> fontSizes;
    final double fontSize;
    if (UniversalPlatform.isMobile) {
      final state = context.read<DocumentPageStyleBloc>().state;
      fontFamily = state.fontFamily;
      fontSize = state.fontLayout.fontSize;
      fontSizes = state.fontLayout.headingFontSizes;
    } else {
      fontFamily = context
          .read<DocumentAppearanceCubit>()
          .state
          .fontFamily
          .orDefault(context.read<AppearanceSettingsCubit>().state.font);
      fontSize = context.read<DocumentAppearanceCubit>().state.fontSize;
      fontSizes = [
        fontSize + 16,
        fontSize + 12,
        fontSize + 8,
        fontSize + 4,
        fontSize + 2,
        fontSize,
      ];
    }
    final headingFontSize = fontSizes.elementAtOrNull(level - 1) ?? fontSize;
    return _enhanceEditorTextStyle(
      baseTextStyle(
        fontFamily,
        fontWeight: level <= 2 ? FontWeight.w700 : FontWeight.w600,
        fontSize: headingFontSize,
      ),
    );
  }

  CodeBlockStyle codeBlockStyleBuilder() {
    final theme = Theme.of(context);
    final afThemeExtension = AFThemeExtension.of(context);
    final fontSize = context.read<DocumentAppearanceCubit>().state.fontSize;
    final fontFamily =
        context.read<DocumentAppearanceCubit>().state.codeFontFamily;
    final effectiveFontFamily =
        fontFamily.isEmpty || fontFamily == builtInCodeFontFamily
            ? 'JetBrains Mono'
            : fontFamily;

    return CodeBlockStyle(
      textStyle: _enhanceEditorTextStyle(
        baseTextStyle(
          effectiveFontFamily,
          fontWeight: FontWeight.w500,
          fontSize: fontSize,
        ).copyWith(
          height: 1.5,
          fontFamilyFallback: const [
            'Geist Mono',
            'RobotoMono',
            'monospace',
          ],
        ),
        fallbackColor: afThemeExtension.onBackground,
      ),
      backgroundColor: EditorSurfaceStyle.codeBlockBackgroundFor(
        theme.brightness,
        afThemeExtension.calloutBGColor,
        isPaper: PaperTheme.isEnabled(context),
      ),
      foregroundColor: afThemeExtension.textColor.withAlpha(180),
    );
  }

  TextStyle calloutBlockStyleBuilder() {
    if (UniversalPlatform.isMobile) {
      final afThemeExtension = AFThemeExtension.of(context);
      final pageStyle = context.read<DocumentPageStyleBloc>().state;
      final fontSize = pageStyle.fontLayout.fontSize;
      final fontFamily = pageStyle.fontFamily ?? defaultFontFamily;
      final baseTextStyle = this.baseTextStyle(
        fontFamily,
        fontSize: fontSize,
      );
      return _enhanceEditorTextStyle(
        baseTextStyle,
        fallbackColor: afThemeExtension.onBackground,
      );
    } else {
      final fontSize = context.read<DocumentAppearanceCubit>().state.fontSize;
      return _enhanceEditorTextStyle(
        baseTextStyle(
          null,
          fontSize: fontSize,
        ).copyWith(
          height: 1.5,
        ),
      );
    }
  }

  TextStyle outlineBlockPlaceholderStyleBuilder() {
    final fontSize = context.read<DocumentAppearanceCubit>().state.fontSize;
    return baseTextStyle(
      null,
      fontSize: fontSize,
    ).copyWith(
      height: 1.5,
      color: AFThemeExtension.of(context).onBackground.withValues(alpha: 0.6),
    );
  }

  TextStyle subPageBlockTextStyleBuilder() {
    if (UniversalPlatform.isMobile) {
      final pageStyle = context.read<DocumentPageStyleBloc>().state;
      final fontSize = pageStyle.fontLayout.fontSize;
      final fontFamily = pageStyle.fontFamily ?? defaultFontFamily;
      return _enhanceEditorTextStyle(
        baseTextStyle(
          fontFamily,
          fontSize: fontSize,
        ),
      );
    } else {
      final fontSize = context.read<DocumentAppearanceCubit>().state.fontSize;
      return _enhanceEditorTextStyle(
        baseTextStyle(
          null,
          fontSize: fontSize,
        ).copyWith(
          height: 1.5,
        ),
      );
    }
  }

  SelectionMenuStyle selectionMenuStyleBuilder() {
    final theme = Theme.of(context);
    final afThemeExtension = AFThemeExtension.of(context);
    return SelectionMenuStyle(
      selectionMenuBackgroundColor: theme.cardColor,
      selectionMenuItemTextColor: afThemeExtension.onBackground,
      selectionMenuItemIconColor: afThemeExtension.onBackground,
      selectionMenuItemSelectedIconColor: theme.colorScheme.onSurface,
      selectionMenuItemSelectedTextColor: theme.colorScheme.onSurface,
      selectionMenuItemSelectedColor: afThemeExtension.greyHover,
      selectionMenuUnselectedLabelColor: afThemeExtension.onBackground,
      selectionMenuDividerColor: afThemeExtension.greyHover,
      selectionMenuLinkBorderColor: afThemeExtension.greyHover,
      selectionMenuInvalidLinkColor: afThemeExtension.onBackground,
      selectionMenuButtonColor: afThemeExtension.greyHover,
      selectionMenuButtonTextColor: afThemeExtension.onBackground,
      selectionMenuButtonIconColor: afThemeExtension.onBackground,
      selectionMenuButtonBorderColor: afThemeExtension.greyHover,
      selectionMenuTabIndicatorColor: afThemeExtension.greyHover,
    );
  }

  InlineActionsMenuStyle inlineActionsMenuStyleBuilder() {
    final theme = Theme.of(context);
    final afThemeExtension = AFThemeExtension.of(context);
    return InlineActionsMenuStyle(
      backgroundColor: theme.cardColor,
      groupTextColor: afThemeExtension.onBackground.withValues(alpha: .8),
      menuItemTextColor: afThemeExtension.onBackground,
      menuItemSelectedColor: theme.colorScheme.secondary,
      menuItemSelectedTextColor: theme.colorScheme.onSurface,
    );
  }

  TextStyle baseTextStyle(
    String? fontFamily, {
    FontWeight? fontWeight,
    double? fontSize,
  }) {
    final resolvedFontFamily = fontFamily ?? defaultFontFamily;
    if (resolvedFontFamily.isEmpty) {
      return ObjectTypeTypography.textStyleForPlatform(
        defaultTargetPlatform,
        fontSize: fontSize,
        fontWeight: fontWeight,
      );
    }

    return getGoogleFontSafely(
      resolvedFontFamily,
      fontWeight: fontWeight ?? defaultFontWeight,
      fontSize: fontSize,
    );
  }

  TextStyle _enhanceEditorTextStyle(
    TextStyle style, {
    Color? fallbackColor,
  }) {
    final theme = Theme.of(context);
    return ObjectTypeTypography.enhanceEditorTextStyle(
      style,
      platform: theme.platform,
      brightness: theme.brightness,
      fallbackColor: fallbackColor ?? AFThemeExtension.of(context).onBackground,
    );
  }

  InlineSpan customizeAttributeDecorator(
    BuildContext context,
    Node node,
    int index,
    TextInsert text,
    TextSpan before,
    TextSpan after,
  ) {
    final span = decorateWithSpellCheck(
      context,
      editorState,
      node,
      index,
      decorateWithSearchHighlight(
        context,
        node,
        index,
        _decorateAttributes(context, node, index, text, before, after),
      ),
    );
    return AppTextRendering.smoothsDocumentText(context)
        ? AppTextRendering.smoothDocumentText(span)
        : span;
  }

  InlineSpan _decorateAttributes(
    BuildContext context,
    Node node,
    int index,
    TextInsert text,
    TextSpan before,
    TextSpan after,
  ) {
    final attributes = text.attributes;
    if (attributes == null) {
      return before;
    }

    final suggestion = attributes[AiWriterBlockKeys.suggestion] as String?;
    final newStyle = suggestion == null
        ? after.style
        : _styleSuggestion(after.style, suggestion);

    if (attributes.backgroundColor != null) {
      final color = EditorFontColors.fromBuiltInColors(
        context,
        attributes.backgroundColor!,
      );
      if (color != null) {
        return TextSpan(
          text: before.text,
          style: newStyle?.merge(
            TextStyle(backgroundColor: color),
          ),
        );
      }
    }

    // try to refresh font here.
    if (attributes.fontFamily != null) {
      if (before.text?.contains('_regular') == true) {
        getGoogleFontSafely(attributes.fontFamily!.parseFontFamilyName());
      } else {
        return TextSpan(
          text: before.text,
          style: newStyle?.merge(
            getGoogleFontSafely(attributes.fontFamily!),
          ),
        );
      }
    }

    // Inline Mentions (Page Reference, Date, Reminder, etc.)
    final mention =
        attributes[MentionBlockKeys.mention] as Map<String, dynamic>?;
    if (mention != null) {
      final type = mention[MentionBlockKeys.type];
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        style: newStyle,
        child: MentionBlock(
          key: ValueKey(
            switch (type) {
              MentionType.page => mention[MentionBlockKeys.pageId],
              MentionType.date => mention[MentionBlockKeys.date],
              _ => MentionBlockKeys.mention,
            },
          ),
          node: node,
          index: index,
          mention: mention,
          textStyle: newStyle,
        ),
      );
    }

    // customize the inline math equation block
    final formula = attributes[InlineMathEquationKeys.formula];
    if (formula is String) {
      return WidgetSpan(
        style: after.style,
        alignment: PlaceholderAlignment.middle,
        child: InlineMathEquation(
          node: node,
          index: index,
          formula: formula,
          textStyle: after.style ?? style().textStyleConfiguration.text,
        ),
      );
    }

    // customize the link on mobile
    final href = attributes[AppFlowyRichTextKeys.href] as String?;
    if (UniversalPlatform.isMobile && href != null) {
      return TextSpan(style: before.style, text: text.text);
    }

    if (suggestion != null) {
      return TextSpan(
        text: before.text,
        style: newStyle,
      );
    }

    if (href != null) {
      return TextSpan(
        style: before.style,
        text: text.text,
        mouseCursor: SystemMouseCursors.click,
      );
    } else {
      return before;
    }
  }

  Widget buildToolbarItemTooltip(
    BuildContext context,
    String id,
    String message,
    Widget child,
  ) {
    final tooltipMessage = _buildTooltipMessage(id, message);
    child = FlowyTooltip(
      richMessage: tooltipMessage,
      preferBelow: false,
      verticalOffset: 24,
      child: child,
    );

    // the align/font toolbar item doesn't need the hover effect
    final toolbarItemsWithoutHover = {
      kFontToolbarItemId,
      kAlignToolbarItemId,
    };

    if (!toolbarItemsWithoutHover.contains(id)) {
      child = Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: FlowyHover(
          style: HoverStyle(
            hoverColor: AFThemeExtension.of(context).greyHover,
          ),
          child: child,
        ),
      );
    }

    return child;
  }

  TextSpan _buildTooltipMessage(String id, String message) {
    final markdownItemTooltips = {
      'underline': (LocaleKeys.toolbar_underline.tr(), 'U'),
      'bold': (LocaleKeys.toolbar_bold.tr(), 'B'),
      'italic': (LocaleKeys.toolbar_italic.tr(), 'I'),
      'strikethrough': (LocaleKeys.toolbar_strike.tr(), 'Shift+S'),
      'code': (LocaleKeys.toolbar_inlineCode.tr(), 'E'),
      'editor.inline_math_equation': (
        LocaleKeys.document_plugins_createInlineMathEquation.tr(),
        'Shift+E'
      ),
    };

    final markdownItemIds = markdownItemTooltips.keys.toSet();
    // the items without shortcuts
    if (!markdownItemIds.contains(id)) {
      return TextSpan(
        text: message,
        style: context.tooltipTextStyle(),
      );
    }

    final tooltip = markdownItemTooltips[id];
    if (tooltip == null) {
      return TextSpan(
        text: message,
        style: context.tooltipTextStyle(),
      );
    }

    final textSpan = TextSpan(
      children: [
        TextSpan(
          text: '${tooltip.$1}\n',
          style: context.tooltipTextStyle(),
        ),
        TextSpan(
          text: (Platform.isMacOS ? '⌘+' : 'Ctrl+') + tooltip.$2,
          style: context.tooltipTextStyle()?.copyWith(
                color: Theme.of(context).hintColor,
              ),
        ),
      ],
    );

    return textSpan;
  }

  TextStyle? _styleSuggestion(TextStyle? style, String suggestion) {
    if (style == null) {
      return null;
    }
    final isLight = Theme.of(context).isLightMode;
    final textColor = isLight ? Color(0xFF007296) : Color(0xFF49CFF4);
    final underlineColor = isLight ? Color(0x33005A7A) : Color(0x3349CFF4);
    return switch (suggestion) {
      AiWriterBlockKeys.suggestionOriginal => style.copyWith(
          color: Theme.of(context).disabledColor,
          decoration: TextDecoration.lineThrough,
        ),
      AiWriterBlockKeys.suggestionReplacement => style.copyWith(
          color: textColor,
          decoration: TextDecoration.underline,
          decorationColor: underlineColor,
          decorationThickness: 1.0,
        ),
      _ => style,
    };
  }

  List<Widget> _buildTextSpanOverlay(
    BuildContext context,
    Node node,
    SelectableMixin delegate,
  ) {
    final delta = node.delta;
    if (delta == null) return [];
    final widgets = <Widget>[];
    final textInserts = delta.whereType<TextInsert>();
    int index = 0;
    final editorState = context.read<EditorState>();
    for (final textInsert in textInserts) {
      if (textInsert.attributes?.href != null) {
        final nodeSelection = Selection(
          start: Position(path: node.path, offset: index),
          end: Position(
            path: node.path,
            offset: index + textInsert.length,
          ),
        );
        final rectList = delegate.getRectsInSelection(nodeSelection);
        if (rectList.isNotEmpty) {
          for (final rect in rectList) {
            widgets.add(
              Positioned(
                left: rect.left,
                top: rect.top,
                child: SizedBox(
                  width: rect.width,
                  height: rect.height,
                  child: LinkHoverTrigger(
                    editorState: editorState,
                    selection: nodeSelection,
                    attribute: textInsert.attributes!,
                    node: node,
                    size: rect.size,
                  ),
                ),
              ),
            );
          }
        }
      }
      index += textInsert.length;
    }
    return widgets;
  }
}
