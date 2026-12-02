class PortVideoModel {
  final String bvid;
  final String cid;
  final String ytbId;
  final String uuid;
  final int votes;
  final bool locked;

  const PortVideoModel({
    required this.bvid,
    required this.cid,
    required this.ytbId,
    required this.uuid,
    required this.votes,
    required this.locked,
  });

  factory PortVideoModel.fromJson(Map<String, dynamic> json) => PortVideoModel(
    bvid: (json['bvID'] ?? json['bvid'] ?? '').toString(),
    cid: (json['cid'] ?? '').toString(),
    ytbId: (json['ytbID'] ?? json['ytbId'] ?? '').toString(),
    uuid: (json['UUID'] ?? json['uuid'] ?? '').toString(),
    votes: (json['votes'] as num?)?.toInt() ?? 0,
    locked: json['locked'] == true || json['locked'] == 1,
  );
}
