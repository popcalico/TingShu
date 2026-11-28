import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingshu/services/recommend_catalog.dart';

void main() {
  group('推荐名录解析', () {
    test('标准形状：{"items": [...]}', () {
      final items = RecommendCatalog.parse('''
{"version":1,"items":[
  {"title":"白眉大侠","author":"单田芳","keyword":"评书 单田芳 白眉大侠"},
  {"title":"三国演义","author":"袁阔成","note":"365 回"}
]}
''');
      expect(items.length, 2);
      expect(items.first.title, '白眉大侠');
      expect(items.first.searchText, '评书 单田芳 白眉大侠');
      // 没给 keyword 就按"评书 演员 书名"拼
      expect(items.last.searchText, '评书 袁阔成 三国演义');
    });

    test('直接是数组也认（手工改文件时容易这么写）', () {
      final items = RecommendCatalog.parse(
        '[{"title":"岳飞传","author":"刘兰芳"}]',
      );
      expect(items.length, 1);
      expect(items.first.searchText, '评书 刘兰芳 岳飞传');
    });

    test('没有标题、空标题、坏条目都跳过，不影响其它条目', () {
      final items = RecommendCatalog.parse('''
{"items":[
  {"author":"单田芳"},
  {"title":"   "},
  {"title":"童林传","author":"单田芳"},
  "not-a-map",
  null
]}
''');
      expect(items.length, 1);
      expect(items.first.title, '童林传');
    });

    test('同一个演员+书名的重复条目只留一条', () {
      final items = RecommendCatalog.parse('''
{"items":[
  {"title":"水浒传","author":"单田芳"},
  {"title":"水浒传","author":"单田芳","note":"重复"},
  {"title":"水浒传","author":"袁阔成"}
]}
''');
      expect(items.length, 2, reason: '不同演员的同一部书是两份不同的录音，都要保留');
    });

    test('非 JSON / 空内容返回空列表，不抛异常', () {
      expect(RecommendCatalog.parse(''), isEmpty);
      expect(RecommendCatalog.parse('<html>404</html>'), isEmpty);
      expect(RecommendCatalog.parse('{"items": "oops"}'), isEmpty);
    });

    test('搜索词显式给了就用显式的（书名可能被 B 站改过）', () {
      final items = RecommendCatalog.parse(
        '[{"title":"聊斋","author":"王玥波","keyword":"王玥波 聊斋 评书全集"}]',
      );
      expect(items.first.searchText, '王玥波 聊斋 评书全集');
    });
  });

  group('名录编辑（手机上改）', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      RecommendCatalog.instance.resetForTest();
      await RecommendCatalog.instance.load();
    });

    test('添加后标记为未同步，并落盘', () async {
      final cat = RecommendCatalog.instance;
      await cat.add(const RecommendItem(title: '岳飞传', author: '刘兰芳'));
      expect(cat.count, 1);
      expect(cat.dirty, isTrue);

      cat.resetForTest();
      await cat.load();
      expect(cat.count, 1, reason: '重启后本地修改还在');
      expect(cat.dirty, isTrue);
    });

    test('修改、删除', () async {
      final cat = RecommendCatalog.instance;
      await cat.add(const RecommendItem(title: '岳飞传', author: '刘兰芳'));
      await cat.updateAt(0, const RecommendItem(title: '杨家将', author: '刘兰芳'));
      expect(cat.items.first.title, '杨家将');

      await cat.removeAt(0);
      expect(cat.items, isEmpty);
      expect(cat.dirty, isTrue);
    });

    test('上移下移改变推荐优先级', () async {
      final cat = RecommendCatalog.instance;
      await cat.add(const RecommendItem(title: 'A'));
      await cat.add(const RecommendItem(title: 'B'));
      await cat.add(const RecommendItem(title: 'C'));

      await cat.move(2, 0);
      expect(cat.items.map((e) => e.title).toList(), ['C', 'A', 'B']);

      await cat.move(0, 2);
      expect(cat.items.map((e) => e.title).toList(), ['A', 'B', 'C']);
    });

    test('越界移动不会崩、也不改数据', () async {
      final cat = RecommendCatalog.instance;
      await cat.add(const RecommendItem(title: 'A'));
      await cat.move(0, 5);
      await cat.move(-1, 0);
      expect(cat.items.length, 1);
      expect(cat.items.first.title, 'A');
    });
  });
}
