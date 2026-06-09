import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'droppoint_theme.dart';

const String kOnboardingCompleteKey = 'dp_onboarding_v1_complete';

Future<void> markOnboardingComplete() async {
  final p = await SharedPreferences.getInstance();
  await p.setBool(kOnboardingCompleteKey, true);
}

Future<bool> isOnboardingComplete() async {
  final p = await SharedPreferences.getInstance();
  return p.getBool(kOnboardingCompleteKey) ?? false;
}

/// First-launch walkthrough (3 slides). Matches auth gradient, Poppins, and login/signup buttons.
class DropPointOnboarding extends StatefulWidget {
  const DropPointOnboarding({super.key, required this.onFinished});

  final VoidCallback onFinished;

  @override
  State<DropPointOnboarding> createState() => _DropPointOnboardingState();
}

class _DropPointOnboardingState extends State<DropPointOnboarding> {
  final PageController _pageController = PageController();
  int _index = 0;

  static const _logoAsset = 'assets/branding/app_logo_ui.png';
  static const _page2Illustration = 'assets/onboarding/onboarding_discover_stations.png';
  static const _page3Illustration = 'assets/onboarding/onboarding_order_track.png';

  static ButtonStyle _onboardingOutlinedNextStyle() {
    return OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      side: BorderSide(color: Colors.white.withOpacity(0.92), width: 1.75),
      padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
      ),
      textStyle: GoogleFonts.poppins(
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
    );
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _next() {
    if (_index < 2) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    } else {
      _finish();
    }
  }

  Future<void> _finish() async {
    await markOnboardingComplete();
    widget.onFinished();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: DPGradients.brandDiagonal,
        ),
        child: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _finish,
                  child: Text(
                    'Skip',
                    style: GoogleFonts.poppins(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.white.withOpacity(0.94),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: PageView(
                  controller: _pageController,
                  onPageChanged: (i) => setState(() => _index = i),
                  children: [
                    _OnboardingSlide(
                      illustration: _page1Logo(),
                      title: 'Welcome to DropPoint',
                      body:
                          'Your source for pure, verified drinking water. Connecting you with trusted local refilling stations.',
                    ),
                    _OnboardingSlide(
                      illustration: _slideImageAsset(
                        _page2Illustration,
                        maxHeight: 240,
                      ),
                      title: 'Discover Certified Stations',
                      body:
                          'Locate nearby stations, view their certifications, compare prices, and read trusted reviews.',
                    ),
                    _OnboardingSlide(
                      illustration: _slideImageAsset(
                        _page3Illustration,
                        maxHeight: 240,
                      ),
                      title: 'Order & Track with Ease',
                      body:
                          'Place one-time or scheduled orders. Seamlessly track your water consumption, gallon usage, and delivery status.',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(3, (i) {
                  final active = i == _index;
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    margin: const EdgeInsets.symmetric(horizontal: 5),
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: active
                          ? Colors.white
                          : Colors.white.withOpacity(0.38),
                    ),
                  );
                }),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 24, 44 + bottomInset),
                child: SizedBox(
                  width: double.infinity,
                  child: _index < 2
                      ? OutlinedButton(
                          onPressed: _next,
                          style: _onboardingOutlinedNextStyle(),
                          child: const Text('Next'),
                        )
                      : FilledButton(
                          onPressed: _next,
                          style: dpPrimaryButtonStyle(
                            background: Colors.white,
                            foreground: DPColors.navy,
                            radius: 14,
                            padding: const EdgeInsets.symmetric(vertical: 15),
                          ),
                          child: const Text('Get Started'),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Widget _page1Logo() {
    return SizedBox(
      height: 200,
      width: double.infinity,
      child: Center(
        child: Image.asset(
          _logoAsset,
          width: 160,
          height: 160,
          fit: BoxFit.contain,
        ),
      ),
    );
  }

  static Widget _slideImageAsset(String path, {required double maxHeight}) {
    return SizedBox(
      height: maxHeight,
      width: double.infinity,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Image.asset(
            path,
            fit: BoxFit.contain,
            alignment: Alignment.center,
            filterQuality: FilterQuality.high,
          ),
        ),
      ),
    );
  }
}

class _OnboardingSlide extends StatelessWidget {
  const _OnboardingSlide({
    required this.illustration,
    required this.title,
    required this.body,
  });

  final Widget illustration;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  illustration,
                  const SizedBox(height: 20),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.poppins(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      height: 1.2,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    body,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.poppins(
                      fontSize: 15,
                      fontWeight: FontWeight.w400,
                      height: 1.45,
                      color: Colors.white.withOpacity(0.9),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
