import 'package:flutter/material.dart';

import 'text_sanitizer.dart';

class TextCleanupScreen extends StatefulWidget {
  final TextSanitizer sanitizer;
  final Map<String, String> bookTitles;
  final String? initialBookId;
  final Future<void> Function(String bookId)? onReapplyBook;

  const TextCleanupScreen({
    super.key,
    required this.sanitizer,
    this.bookTitles = const {},
    this.initialBookId,
    this.onReapplyBook,
  });

  @override
  State<TextCleanupScreen> createState() => _TextCleanupScreenState();
}

class _TextCleanupScreenState extends State<TextCleanupScreen> {
  String? _bookId;
  bool _loading = true;
  bool _reapplying = false;
  String? _notice;
  final TextEditingController _pipelineSample = TextEditingController(
    text:
        '1 walked down the street-\ncorner ,  and saw   Chapter 1 .\n'
        'It was a strange\nmorning . . .',
  );

  TextSanitizer get sanitizer => widget.sanitizer;

  @override
  void initState() {
    super.initState();
    _bookId = widget.initialBookId;
    _loading = !sanitizer.isLoaded;
    sanitizer.addListener(_onSanitizerChanged);
    if (_loading) {
      sanitizer.load().then((_) {
        if (mounted) setState(() => _loading = false);
      });
    }
  }

  void _onSanitizerChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    sanitizer.removeListener(_onSanitizerChanged);
    _pipelineSample.dispose();
    super.dispose();
  }

  Future<bool> _save(Future<void> action, {String? successMessage}) async {
    try {
      await action;
      if (mounted) {
        setState(() {
          _notice =
              successMessage ??
              'Saved. Reader text updates immediately; regenerate chapters to update existing narration audio.';
        });
      }
      return true;
    } catch (error) {
      if (mounted) {
        setState(() {
          _notice = 'Could not save text cleanup settings: $error';
        });
      }
      return false;
    }
  }

  Future<void> _updateToggle(
    OcrSanitizerToggles Function(OcrSanitizerToggles current) transform,
  ) async {
    final current = sanitizer.effectiveToggles(_bookId);
    final next = transform(current);
    if (_bookId == null) {
      await _save(sanitizer.setGlobalToggles(next));
    } else {
      await _save(sanitizer.setBookToggles(_bookId!, next));
    }
  }

  Future<void> _editRule([RegexCleanupRule? existing]) async {
    final result = await showDialog<RegexCleanupRule>(
      context: context,
      builder: (_) => _RegexRuleEditorDialog(
        existing: existing,
        bookId: _bookId,
      ),
    );
    if (result == null || !mounted) return;
    if (existing == null) {
      await _save(sanitizer.addRule(result));
    } else {
      await _save(sanitizer.updateRule(result));
    }
  }

  Future<void> _reapplyCurrentBook() async {
    final targetBookId = _bookId;
    if (_reapplying) return;
    setState(() => _reapplying = true);
    try {
      if (targetBookId != null && widget.onReapplyBook != null) {
        await widget.onReapplyBook!(targetBookId);
      } else {
        sanitizer.reapply();
      }
      if (!mounted) return;
      final label = targetBookId != null
          ? (widget.bookTitles[targetBookId] ?? 'this book')
          : 'your library';
      setState(() => _notice = 'Re-applied text cleanup to $label.');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Re-applied text cleanup to $label.')),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _notice = 'Could not re-apply cleanup: $error');
    } finally {
      if (mounted) setState(() => _reapplying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final toggles = sanitizer.effectiveToggles(_bookId);
    final isBookScope = _bookId != null;
    final hasBookOverride =
        isBookScope && sanitizer.hasBookToggleOverride(_bookId!);
    final scopeRules = sanitizer.rulesForScope(_bookId);
    final globalActiveRuleCount = isBookScope
        ? sanitizer.rulesForScope(null).where((r) => r.isEnabled).length
        : 0;
    final previewOutput = sanitizer.sanitizeText(
      _pipelineSample.text,
      bookId: _bookId,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Text Cleanup'),
        actions: [
          if (isBookScope)
            TextButton.icon(
              onPressed: _reapplying ? null : _reapplyCurrentBook,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Re-apply'),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (widget.bookTitles.isNotEmpty || _bookId != null)
                  DropdownButtonFormField<String>(
                    initialValue: _bookId ?? '',
                    decoration: const InputDecoration(
                      labelText: 'Scope (Global / This Book)',
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: '',
                        child: Text('Global (All Books & Articles)'),
                      ),
                      for (final entry in widget.bookTitles.entries)
                        DropdownMenuItem(
                          value: entry.key,
                          child: Text(
                            'This Book: ${entry.value}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      if (_bookId != null &&
                          !widget.bookTitles.containsKey(_bookId))
                        DropdownMenuItem(
                          value: _bookId!,
                          child: const Text('This Book'),
                        ),
                    ],
                    isExpanded: true,
                    onChanged: (value) => setState(
                      () => _bookId = (value == null || value.isEmpty)
                          ? null
                          : value,
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  'Cleanup runs non-destructively on extracted chapter text after HTML parsing and before the pronunciation dictionary and TTS engine. Source EPUB files are never modified.',
                  style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                if (_notice != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      _notice!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                          child: Text(
                            'Built-in OCR Sanitizer',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (isBookScope)
                          SwitchListTile(
                            key: const Key('book-ocr-override-switch'),
                            title: const Text('Override global OCR settings'),
                            subtitle: Text(
                              hasBookOverride
                                  ? 'Using custom OCR toggles for this book.'
                                  : 'Inheriting global OCR toggles.',
                            ),
                            value: hasBookOverride,
                            onChanged: (enabled) {
                              if (enabled) {
                                _save(
                                  sanitizer.setBookToggles(
                                    _bookId!,
                                    sanitizer.globalToggles,
                                  ),
                                );
                              } else {
                                _save(
                                  sanitizer.setBookToggles(_bookId!, null),
                                );
                              }
                            },
                          ),
                        if (isBookScope) const Divider(height: 1),
                        SwitchListTile(
                          key: const Key('toggle-fix-split-hyphens'),
                          title: const Text(
                            'Fix Split Hyphens & Hard Line Breaks',
                          ),
                          subtitle: const Text(
                            'Rejoins hyphenated wraps (word-\\nnext → wordnext) and unwraps mid-sentence breaks before lowercase words.',
                          ),
                          value: toggles.fixSplitHyphens,
                          onChanged: (value) => _updateToggle(
                            (t) => t.copyWith(fixSplitHyphens: value),
                          ),
                        ),
                        SwitchListTile(
                          key: const Key('toggle-fix-ocr-one'),
                          title: const Text('Fix OCR 1 to I'),
                          subtitle: const Text(
                            'Replaces standalone "1" with "I" while preserving headings (Chapter 1, Part 1), dates, and numbers.',
                          ),
                          value: toggles.fixOcrOneToI,
                          onChanged: (value) => _updateToggle(
                            (t) => t.copyWith(fixOcrOneToI: value),
                          ),
                        ),
                        SwitchListTile(
                          key: const Key('toggle-normalize-whitespace'),
                          title: const Text('Normalize Whitespace'),
                          subtitle: const Text(
                            'Collapses multiple spaces, tabs, and stray non-breaking spaces without removing paragraph breaks.',
                          ),
                          value: toggles.normalizeWhitespace,
                          onChanged: (value) => _updateToggle(
                            (t) => t.copyWith(normalizeWhitespace: value),
                          ),
                        ),
                        SwitchListTile(
                          key: const Key('toggle-fix-ocr-punctuation'),
                          title: const Text('Fix OCR Punctuation'),
                          subtitle: const Text(
                            'Removes stray spaces before punctuation ( , . ? !) and normalizes broken ellipses and quotes.',
                          ),
                          value: toggles.fixOcrPunctuation,
                          onChanged: (value) => _updateToggle(
                            (t) => t.copyWith(fixOcrPunctuation: value),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      isBookScope
                          ? 'Book Regex Rules'
                          : 'Global Regex Rules',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    FilledButton.icon(
                      key: const Key('add-regex-rule-button'),
                      onPressed: () => _editRule(),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add rule'),
                    ),
                  ],
                ),
                if (isBookScope && globalActiveRuleCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 8),
                    child: Text(
                      '$globalActiveRuleCount enabled global regex '
                      '${globalActiveRuleCount == 1 ? 'rule also runs' : 'rules also run'} '
                      'before these book-specific rules.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (scopeRules.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      isBookScope
                          ? 'No book-specific regex rules yet.'
                          : 'No custom global regex rules yet.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                for (final rule in scopeRules)
                  Card(
                    margin: const EdgeInsets.only(top: 8),
                    child: Column(
                      children: [
                        ListTile(
                          title: Text(
                            rule.name.isEmpty ? rule.pattern : rule.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '/${rule.pattern}/${rule.ignoreCase ? 'i' : ''}  →  '
                            '${rule.replacement.isEmpty ? '(delete)' : '"${rule.replacement}"'}',
                            style: const TextStyle(fontFamily: 'monospace'),
                          ),
                          onTap: () => _editRule(rule),
                          trailing: Switch(
                            key: ValueKey('regex-enable-${rule.id}'),
                            value: rule.isEnabled,
                            onChanged: (enabled) =>
                                _save(sanitizer.toggleRule(rule.id, enabled)),
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () => _editRule(rule),
                              child: const Text('Edit'),
                            ),
                            TextButton(
                              onPressed: () =>
                                  _save(sanitizer.deleteRule(rule.id)),
                              child: const Text('Delete'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                if (isBookScope) ...[
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    key: const Key('reapply-cleanup-button'),
                    onPressed: _reapplying ? null : _reapplyCurrentBook,
                    icon: const Icon(Icons.refresh),
                    label: Text(
                      _reapplying ? 'Re-applying…' : 'Re-apply Cleanup',
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Live Pipeline Preview',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          key: const Key('pipeline-preview-input'),
                          controller: _pipelineSample,
                          maxLines: 3,
                          decoration: const InputDecoration(
                            labelText: 'Before (paste messy text)',
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'After',
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                        const SizedBox(height: 4),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Theme.of(
                              context,
                            ).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: SelectableText(
                            previewOutput,
                            key: const Key('pipeline-preview-output'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _RegexRuleEditorDialog extends StatefulWidget {
  final RegexCleanupRule? existing;
  final String? bookId;

  const _RegexRuleEditorDialog({this.existing, this.bookId});

  @override
  State<_RegexRuleEditorDialog> createState() => _RegexRuleEditorDialogState();
}

class _RegexRuleEditorDialogState extends State<_RegexRuleEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _pattern;
  late final TextEditingController _replacement;
  late final TextEditingController _sample;
  late bool _ignoreCase;
  late bool _isEnabled;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    _pattern = TextEditingController(text: existing?.pattern ?? '');
    _replacement = TextEditingController(text: existing?.replacement ?? '');
    _sample = TextEditingController(
      text: 'Paste a messy snippet here to test your regex rule.',
    );
    _ignoreCase = existing?.ignoreCase ?? false;
    _isEnabled = existing?.isEnabled ?? true;
  }

  @override
  void dispose() {
    _name.dispose();
    _pattern.dispose();
    _replacement.dispose();
    _sample.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final patternText = _pattern.text;
    final validationError = RegexCleanupRule.validatePattern(
      patternText,
      ignoreCase: _ignoreCase,
    );
    final draft = RegexCleanupRule(
      id: widget.existing?.id ?? '',
      name: _name.text.trim(),
      pattern: patternText,
      replacement: _replacement.text,
      isEnabled: true,
      ignoreCase: _ignoreCase,
      bookId: widget.existing?.bookId ?? widget.bookId,
    );
    final previewBefore = _sample.text;
    final previewAfter = validationError == null
        ? TextSanitizerConfig(rules: [draft]).sanitizeText(previewBefore)
        : previewBefore;
    final changed = validationError == null && previewAfter != previewBefore;

    return AlertDialog(
      title: Text(widget.existing == null ? 'Add Regex Rule' : 'Edit Regex Rule'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('regex-rule-name'),
                controller: _name,
                decoration: const InputDecoration(
                  labelText: 'Rule name',
                  hintText: 'e.g., Remove page footers',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('regex-rule-pattern'),
                controller: _pattern,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: InputDecoration(
                  labelText: 'Regex pattern',
                  hintText: r'e.g., Page\s+\d+\s+of\s+\d+',
                  errorText: patternText.isEmpty ? null : validationError,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('regex-rule-replacement'),
                controller: _replacement,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: const InputDecoration(
                  labelText: 'Replacement',
                  hintText: r'Leave blank to delete; supports $1, $2',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                key: const Key('regex-rule-ignore-case'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Ignore case'),
                value: _ignoreCase,
                onChanged: (value) => setState(() => _ignoreCase = value),
              ),
              SwitchListTile(
                key: const Key('regex-rule-enabled'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Enabled'),
                value: _isEnabled,
                onChanged: (value) => setState(() => _isEnabled = value),
              ),
              const Divider(height: 20),
              Text(
                'Preview / Test',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('regex-rule-preview-input'),
                controller: _sample,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Before',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'After',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  Text(
                    validationError != null
                        ? 'Invalid pattern'
                        : changed
                            ? 'Matched'
                            : 'No change',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: validationError != null
                          ? Theme.of(context).colorScheme.error
                          : changed
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(
                  previewAfter,
                  key: const Key('regex-rule-preview-output'),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('regex-rule-save-button'),
          onPressed: validationError != null
              ? null
              : () {
                  final id = widget.existing?.id.isNotEmpty == true
                      ? widget.existing!.id
                      : DateTime.now().microsecondsSinceEpoch.toString();
                  final trimmedName = _name.text.trim();
                  Navigator.pop(
                    context,
                    RegexCleanupRule(
                      id: id,
                      name: trimmedName.isEmpty ? patternText : trimmedName,
                      pattern: patternText,
                      replacement: _replacement.text,
                      isEnabled: _isEnabled,
                      ignoreCase: _ignoreCase,
                      bookId: widget.existing?.bookId ?? widget.bookId,
                    ),
                  );
                },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
