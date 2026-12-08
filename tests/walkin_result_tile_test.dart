import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memoix/features/omnibar/walkin_result_tile.dart';
import 'package:memoix/features/rag/services/walkin_ranker.dart';

import 'walkin_test_support.dart';

Widget _host(Widget child) =>
    MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

void main() {
  testWidgets('shows the match reason, time and cuisine', (tester) async {
    final match = WalkinMatch(
      result: walkinResult('Larb', cuisine: 'Thai', time: '35m'),
      score: 1,
      matchReasons: const ['cuisine: Thai', 'time: 35m, within 40 min'],
    );
    var tapped = false;

    await tester.pumpWidget(_host(WalkinResultTile(
      match: match,
      courseLabel: 'Mains',
      onTap: () => tapped = true,
    )));

    expect(find.text('Larb'), findsOneWidget);
    expect(find.text('Thai · 35m'), findsOneWidget);
    expect(
      find.text('Matched on: cuisine: Thai, time: 35m, within 40 min'),
      findsOneWidget,
    );

    await tester.tap(find.text('Larb'));
    expect(tapped, isTrue);
  });

  testWidgets('shows a vector similarity band as the reason', (tester) async {
    final match = WalkinMatch(
      result: walkinResult('Short rib', cuisine: 'French', time: '3h'),
      score: 1,
      matchReasons: const ['vector match: strong'],
    );

    await tester.pumpWidget(_host(WalkinResultTile(
      match: match,
      courseLabel: 'Mains',
      onTap: () {},
    )));

    expect(find.text('Matched on: vector match: strong'), findsOneWidget);
  });

  testWidgets('says so when cuisine or time is not listed', (tester) async {
    final match = WalkinMatch(
      result: walkinResult('Mystery'),
      score: 0,
      matchReasons: const ['general match'],
    );

    await tester.pumpWidget(_host(WalkinResultTile(
      match: match,
      courseLabel: 'Mains',
      onTap: () {},
    )));

    expect(find.text('Cuisine not listed · Time not listed'), findsOneWidget);
  });

  testWidgets('the reason line is shown only when supplied', (tester) async {
    final match = WalkinMatch(
      result: walkinResult('Larb', cuisine: 'Thai', time: '35m'),
      score: 1,
      matchReasons: const ['cuisine: Thai'],
    );

    await tester.pumpWidget(_host(WalkinResultTile(
      match: match,
      courseLabel: 'Mains',
      onTap: () {},
    )));
    expect(find.text("This one's been waiting."), findsNothing);

    await tester.pumpWidget(_host(WalkinResultTile(
      match: match,
      courseLabel: 'Mains',
      reason: "This one's been waiting.",
      onTap: () {},
    )));
    expect(find.text("This one's been waiting."), findsOneWidget);
    // The factual match line stays alongside the reason line.
    expect(find.text('Matched on: cuisine: Thai'), findsOneWidget);
  });
}
