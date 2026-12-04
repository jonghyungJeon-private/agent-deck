# Mermaid 사본 (Markdown 미리보기의 다이어그램용)

- mermaid v12.4.1 (MIT, `LICENSE`) — https://github.com/mermaid-js/mermaid
- 받은 곳: https://cdn.jsdelivr.net/npm/mermaid@12.4.1/dist/mermaid.min.js (고치지 않은 원본)
- sha256: `9b5293fd4b93ee841010d1089147c585d2a29a7f9605070d2a0d8d3c32f90820`

앱은 이 파일을 미리보기 화면이 아니라 따로 띄운 보이지 않는 웹 화면(`MermaidRenderer`, Sources/AgentDeck/MermaidRenderer.swift)의
앱 전용 스크립트 세계에서 돌려 SVG 를 만든다(페이지 스크립트 꺼짐, CSP 로 네트워크 막음). 만든 SVG 는 미리보기에 `<img src="data:image/svg+xml…">`
그림으로만 넣는다(그림 안의 스크립트는 돌지 않고 바깥 자원도 읽지 않는다). `scripts/build-term-proto.sh` 가 `mermaid.min.js`·`LICENSE` 를
앱 묶음 `Contents/Resources/Mermaid/` 로 복사한다. 올릴 때는 같은 주소에서 정확한 버전으로 받고 위 버전·해시를 고친다.
