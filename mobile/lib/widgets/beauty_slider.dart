import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import '../models/beauty.dart';

/// 뷰티 세기 슬라이더 (0 = 끔 ~ 100). 움직이는 동안 미리보기에 바로 보이고, 손을 떼면 저장한다.
class BeautySlider extends StatelessWidget {
  const BeautySlider({
    super.key,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final percent = Beauty.percent(value);
    return Container(
      height: 44,
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.only(left: 14, right: 6),
      decoration: BoxDecoration(
        color: AppTheme.scrim,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.face_retouching_natural,
            size: 18,
            color: AppTheme.white,
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: AppTheme.coral,
                inactiveTrackColor: AppTheme.whiteFaint,
                thumbColor: AppTheme.white,
                overlayColor: AppTheme.coral.withValues(alpha: 0.2),
                trackHeight: 3,
              ),
              child: Slider(
                value: Beauty.clamp(value),
                semanticFormatterCallback: (v) =>
                    Beauty.isOff(v) ? '뷰티 끔' : '뷰티 ${Beauty.percent(v)}',
                onChanged: onChanged,
                onChangeEnd: onChangeEnd,
              ),
            ),
          ),
          SizedBox(
            width: 34,
            child: Text(
              percent == 0 ? '끔' : '$percent',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppTheme.white,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
