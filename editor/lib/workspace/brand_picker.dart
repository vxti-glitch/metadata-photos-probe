// Dart · brand_picker.dart · Flutter · browse device brands
part of '../metadata_form.dart';

class _BrandPickerSheet extends StatelessWidget {
  const _BrandPickerSheet({
    required this.brands,
    required this.selectedBrand,
    this.profiles,
  });

  final List<String> brands;
  final String? selectedBrand;
  final List<CameraProfile>? profiles;

  String _brandGlyph(String brand) {
    switch (brand.toLowerCase()) {
      case 'apple':
        return '';
      case 'google':
        return 'G';
      case 'samsung':
        return 'S';
      default:
        return brand.isNotEmpty ? brand.substring(0, 1).toUpperCase() : '?';
    }
  }

  String _brandSubtitle(String brand) {
    final count = profiles?.where((p) => p.brand == brand).length;
    if (brand.toLowerCase() == 'apple') {
      return count != null
          ? '$count researched iPhone models'
          : 'Apple iPhone models';
    } else if (brand.toLowerCase() == 'google') {
      return count != null
          ? '$count Pixel phone models'
          : 'Google Pixel models';
    } else if (brand.toLowerCase() == 'samsung') {
      return count != null
          ? '$count Galaxy S-series models'
          : 'Samsung Galaxy models';
    }
    return count != null ? '$count camera models' : '$brand models';
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 5,
              margin: const EdgeInsets.only(bottom: 14),
              decoration: BoxDecoration(
                color: AppTheme.of(context).border,
                borderRadius: BorderRadius.circular(2.5),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Select Brand',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: AppTheme.of(context).text,
                            ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${brands.length} camera manufacturers available',
                        style: TextStyle(
                          fontSize: 11,
                          color: AppTheme.of(context).muted,
                        ),
                      ),
                    ],
                  ),
                ),
                InkWell(
                  onTap: () => Navigator.of(context).pop(),
                  borderRadius: BorderRadius.circular(22),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    child: Center(
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: AppTheme.of(context).border,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: AppTheme.of(context).muted,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Flexible(
              child: Container(
                decoration: BoxDecoration(
                  color: AppTheme.of(context).surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppTheme.of(context).border),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListView.separated(
                  shrinkWrap: true,
                  physics: const ClampingScrollPhysics(),
                  padding: EdgeInsets.zero,
                  itemCount: brands.length,
                  separatorBuilder: (context, index) => Divider(
                    height: 1,
                    thickness: 1,
                    indent: 56,
                    endIndent: 16,
                    color: AppTheme.of(context).border,
                  ),
                  itemBuilder: (context, index) {
                    final b = brands[index];
                    final isSelected = selectedBrand == b;
                    return InkWell(
                      onTap: () => Navigator.of(context).pop(b),
                      child: Container(
                        color: isSelected
                            ? AppTheme.of(context).border
                            : Colors.transparent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: AppTheme.of(context).border,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                _brandGlyph(b),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  color: AppTheme.of(context).text,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    b,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: isSelected
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                      color: isSelected
                                          ? AppTheme.of(context).accent
                                          : AppTheme.of(context).text,
                                    ),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    _brandSubtitle(b),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: AppTheme.of(context).muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isSelected)
                              Container(
                                width: 20,
                                height: 20,
                                decoration: BoxDecoration(
                                  color: AppTheme.of(context).accent,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.check_rounded,
                                  size: 13,
                                  color: AppTheme.of(context).text,
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
