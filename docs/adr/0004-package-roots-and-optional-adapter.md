# ADR-0004 — 실제 SDK 루트와 선택형 adapter

- 최초 결정: 2026-09-20
- 현재 기준: 2026-12-04. package 경계 유지, 이전 Aco adapter 폐기 반영.

## 결정

Runo repository root의 `Package.swift`는 concrete products를 각각 공개한다. Agent kernel package는 `Agent/RunoPackage/`, 모델 계층은 `Model/`, provider는 `Providers/`에 둔다. 하위 manifest는 독립 개발·검증에 사용한다. ASK는 `Knowledge/ASK/`에서 독립성을 유지한다.

소비 앱은 필요한 product와 공통 UI를 선택하고 scene·데이터·권한·도구를 조립한다. 배포 전용 facade·runtime owner·provider routing을 추가하지 않는다. 검증 소비자는 Qualification에 두며 별도 제품 앱으로 확장하지 않는다.

## 폐기한 이전 결정

이전에는 Aco adapter를 MigrationHold에 보존했다. 사용자의 명시적 폐기 요청으로 이 영역과 이전 public API를 제거했다. 호환 wrapper·데이터 migration·옛 package 경로를 재생성하지 않는다.

## 적용 범위

Core/kernel은 provider·knowledge·UI에 역의존하지 않는다. optional product를 쓰지 않는 소비자에게 해당 기능의 실행 상태를 강제하지 않는다. 배포 루트·선택 source closure·OS 하한·현재 의존성은 [PACKAGING](../PACKAGING.md)을 따른다. 구조 결정은 native qualification 성공을 뜻하지 않는다.
