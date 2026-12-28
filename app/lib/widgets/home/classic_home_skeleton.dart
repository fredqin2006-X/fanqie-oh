import 'package:flutter/material.dart';

import 'home_shelf.dart';
import 'home_skeleton.dart';

class ClassicHomeSkeleton extends StatelessWidget {
  const ClassicHomeSkeleton({
    super.key,
    this.loadingStatus = '正在加载内容…',
    this.showLoadingStatus = false,
  });

  final String loadingStatus;
  final bool showLoadingStatus;

  @override
  Widget build(BuildContext context) => HomeSkeletonFrame(
    loadingStatus: loadingStatus,
    showLoadingStatus: showLoadingStatus,
    continueRow: Padding(
      padding: EdgeInsets.fromLTRB(homeGutter, 10, homeGutter, 10),
      child: Row(
        children: [
          HomeSkeletonBar(width: 52, height: 11, radius: 4),
          SizedBox(width: 8),
          Expanded(child: HomeSkeletonBar(height: 12, radius: 4)),
        ],
      ),
    ),
    sectionHeader: HomeSkeletonBar(width: 96, height: 18, radius: 4),
    card: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(aspectRatio: 5 / 7, child: HomeSkeletonBar(radius: 12)),
        SizedBox(height: 8),
        HomeSkeletonBar(height: 14, radius: 4),
        SizedBox(height: 6),
        FractionallySizedBox(
          widthFactor: 0.55,
          alignment: Alignment.centerLeft,
          child: HomeSkeletonBar(height: 14, radius: 4),
        ),
        SizedBox(height: 6),
        FractionallySizedBox(
          widthFactor: 0.4,
          alignment: Alignment.centerLeft,
          child: HomeSkeletonBar(height: 10, radius: 4),
        ),
      ],
    ),
  );
}
