import { CookieSnapshotStorage } from './CookieSnapshotStorage';

export class PrivateModeCookieSnapshotRepository extends CookieSnapshotStorage {
  constructor() {
    super('private');
  }
}
