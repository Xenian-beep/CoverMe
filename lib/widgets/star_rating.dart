import 'package:flutter/material.dart';

// Five stars with half steps and the number next to them. [rating] is on the 0-10 scale the catalogue stores, so 10 is five full stars. [sources] adds "· 3 sites" when the value is an average over several sources.
class StarRating extends StatelessWidget {
  final double rating;
  final double size;
  final int sources;

  const StarRating({
    super.key,
    required this.rating,
    this.size = 14,
    this.sources = 1,
  });

  @override
  Widget build(BuildContext context) {
    if (rating <= 0) return const SizedBox.shrink();

    final stars = (rating / 2).clamp(0.0, 5.0).toDouble();
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 5; i++)
          Icon(
            stars >= i + 1
                ? Icons.star
                : (stars >= i + 0.5 ? Icons.star_half : Icons.star_border),
            size: size,
            color: Colors.amber,
          ),
        const SizedBox(width: 4),
        Text(
          stars.toStringAsFixed(1),
          style: TextStyle(fontSize: size - 2, fontWeight: FontWeight.w600),
        ),
        if (sources > 1)
          Text(
            ' · $sources sites',
            style: TextStyle(fontSize: size - 3, color: muted),
          ),
      ],
    );
  }
}