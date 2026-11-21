# MacCharge 아이콘 제작 기록

- 방식: 내장 image_gen (CLI/API 키 사용 없음).
- 최종 자산: `MacCharge-blue.png` (RGBA PNG, 투명 배경).
- 사용자 참고 이미지: 초록색 둥근 사각형 + 입체 흰 글자. M으로 바꾸고 네이버 연상을 줄이도록 딥블루 선택.
- `MacCharge-green-reference.png`는 중간 디자인 기록이며 앱 패키지에는 포함하지 않음.

최종 편집 프롬프트:

> Change only the green rounded-square tile and its green-tinted shadows to a rich deep sapphire blue (#1457D9 base, natural lighter blue highlights and darker navy shadows). Keep the bold white three-dimensional uppercase M, sculpted rounded edges, composition, squircle proportions and 84% icon padding. Preserve a true transparent alpha background outside the tile; no white, gray or black rectangular backdrop. Clean isolated colored pixels around the silhouette. Keep only a restrained smooth shadow close to the icon. No new symbols or text except M.

크기 변환은 `Scripts/MakeIcon.swift`로 수행하며 모든 크기의 알파 채널과 마스터 네 모서리의 완전 투명을 확인합니다.
